import {
  Any,
  FlutterEngine,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult
} from '@ohos/flutter_ohos';
import { bundleManager } from '@kit.AbilityKit';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import hilog from '@ohos.hilog';
import { RssCheckLock } from '../rssbackground/RssCheckLock';

const TAG: string = 'NexHubRssBackground';
const CHANNEL: string = 'nexhub/rss_background';

/** 延迟任务 id（应用内唯一）。 */
const WORK_ID: number = 4101;

/** 托管定时任务的扩展 Ability（module.json5 里的 type=workScheduler 条目）。 */
const WORK_ABILITY: string = 'RssWorkSchedulerAbility';

/**
 * 鸿蒙延迟任务的重复间隔下限：2 小时。
 *
 * 用户选的 15 分钟 / 30 分钟 / 1 小时在鸿蒙上都会被抬到 2 小时；具体执行时刻
 * 由系统统一调度（按应用活跃度分配每日配额），可能晚于间隔。设置页会如实
 * 显示系统实际生效的间隔。
 */
const MIN_INTERVAL_MINUTES: number = 120;

/**
 * RSS 后台检测的主 isolate 侧通道（`nexhub/rss_background`）。
 *
 * - `schedule` / `cancel` / `status`：登记、取消、查询系统延迟任务；
 * - `lock` / `unlock`：检测互斥锁（见 RssCheckLock）。
 *
 * 同时把主引擎记下来：后台扩展到点后先看主引擎还活着没有，活着就直接让主
 * isolate 检测（普通一次检测，通知走通知插件），否则才临时拉起无界面引擎。
 */
export default class RssBackgroundPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;

  private static mainEngine: FlutterEngine | null = null;

  /** 主 isolate 是否仍在运行；不在则后台扩展走无界面引擎。 */
  static getMainEngine(): FlutterEngine | null {
    const engine: FlutterEngine | null = RssBackgroundPlugin.mainEngine;
    if (engine == null) {
      return null;
    }
    try {
      return engine.getDartExecutor().isExecutingDart() ? engine : null;
    } catch (e) {
      return null;
    }
  }

  getUniqueClassName(): string {
    return 'RssBackgroundPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    RssBackgroundPlugin.mainEngine = binding.getFlutterEngine();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (RssBackgroundPlugin.mainEngine == this.engineOf(binding)) {
      RssBackgroundPlugin.mainEngine = null;
    }
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null);
      this.channel = null;
    }
  }

  private engineOf(binding: FlutterPluginBinding): FlutterEngine {
    return binding.getFlutterEngine();
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'schedule':
        this.schedule(call, result);
        return;
      case 'cancel':
        this.cancel(result);
        return;
      case 'status':
        this.queryStatus(result);
        return;
      case 'lock':
        this.acquire(call, result);
        return;
      case 'unlock':
        this.release(call, result);
        return;
      default:
        result.notImplemented();
    }
  }

  private schedule(call: MethodCall, result: MethodResult): void {
    const raw: Any = call.argument('intervalMinutes');
    const requested: number = typeof raw === 'number' ? raw as number : 60;
    const minutes: number = Math.max(Math.trunc(requested), MIN_INTERVAL_MINUTES);
    try {
      const info: workScheduler.WorkInfo = {
        workId: WORK_ID,
        bundleName: this.bundleName(),
        abilityName: WORK_ABILITY,
        // 重启后保留；条件是「有网」。
        isPersisted: true,
        isRepeat: true,
        repeatCycleTime: minutes * 60 * 1000,
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      };
      workScheduler.startWork(info);
      hilog.info(0x0000, TAG, 'work scheduled every %{public}d min', minutes);
      result.success(null);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'startWork failed: %{public}s', err.message);
      result.error('schedule_failed', err.message, '');
    }
  }

  private cancel(result: MethodResult): void {
    try {
      // 应用内只有 RSS 使用延迟任务，整表清空即取消。
      workScheduler.stopAndClearWorks();
      hilog.info(0x0000, TAG, 'work cancelled');
      result.success(null);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'stop works failed: %{public}s', err.message);
      result.error('cancel_failed', err.message, '');
    }
  }

  private queryStatus(result: MethodResult): void {
    workScheduler.obtainAllWorks()
      .then((works: Array<workScheduler.WorkInfo>) => {
        let mine: workScheduler.WorkInfo | null = null;
        for (const work of works) {
          if (work.workId == WORK_ID) {
            mine = work;
            break;
          }
        }
        const map: Map<string, Object> = new Map<string, Object>();
        map.set('scheduled', mine != null);
        const cycle: number | undefined = mine?.repeatCycleTime;
        if (cycle != undefined) {
          map.set('intervalMinutes', Math.round(cycle / 60000));
        }
        result.success(map);
      })
      .catch((e: BusinessError) => {
        hilog.warn(0x0000, TAG, 'obtainAllWorks failed: %{public}s', e.message);
        result.success(new Map<string, Object>());
      });
  }

  private acquire(call: MethodCall, result: MethodResult): void {
    const token: string = this.stringArg(call, 'token');
    const raw: Any = call.argument('timeoutMs');
    const timeout: number = typeof raw === 'number' ? raw as number : 0;
    if (token.length == 0) {
      result.success(false);
      return;
    }
    RssCheckLock.acquire(token, timeout).then((ok: boolean) => {
      result.success(ok);
    });
  }

  private release(call: MethodCall, result: MethodResult): void {
    RssCheckLock.release(this.stringArg(call, 'token'));
    result.success(null);
  }

  private stringArg(call: MethodCall, key: string): string {
    const raw: Any = call.argument(key);
    return typeof raw === 'string' ? raw as string : '';
  }

  private bundleName(): string {
    return bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).name;
  }
}
