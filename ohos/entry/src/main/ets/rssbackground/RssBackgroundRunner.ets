import {
  Any,
  BinaryMessenger,
  FlutterEngine,
  FlutterInjector,
  MethodChannel,
} from '@ohos/flutter_ohos';
// DartEntrypoint 是引擎内部类，未随主库导出（index 只导出 DartExecutor /
// DartCallback），这里直接引文件——与 shuyuan 页引 LayoutMode 同一做法。
// ignore: dependency on internal path
import { DartEntrypoint } from '@ohos/flutter_ohos/src/main/ets/embedding/engine/dart/DartExecutor';
import common from '@ohos.app.ability.common';
import Want from '@ohos.app.ability.Want';
import { bundleManager, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import hilog from '@ohos.hilog';
import SharedPreferencesOhosPlugin from 'shared_preferences_ohos';
import PathProviderPlugin from 'path_provider_ohos';
import RssBackgroundPlugin from '../plugins/RssBackgroundPlugin';
import { RssLockChannel } from './RssCheckLock';

const TAG: string = 'NexHubRssRunner';

/** 原生 → Dart 的任务通道（与安卓同协议）。 */
const TASK_CHANNEL: string = 'nexhub/rss_background_task';

/** 单次检测给 Dart 的时间预算：到点后不再开始抓新的订阅源。 */
const CHECK_BUDGET_MS: number = 60 * 1000;

const MAIN_CHECK_TIMEOUT_MS: number = 90 * 1000;
const HEADLESS_CHECK_TIMEOUT_MS: number = 150 * 1000;

/** 通知 id：与前台通知插件一致，每轮覆盖上一条。 */
const NOTIFICATION_ID: number = 1001;

/**
 * 后台检测执行器（延迟任务到点时调用）。
 *
 * 两条路，与安卓侧同构：
 * 1. 主 isolate 还在 → 直接把检测交给它（通知走通知插件，行为与前台一致）；
 * 2. 应用未运行 → 临时拉起一个无界面 Flutter 引擎，执行 main.dart 的
 *    `rssBackgroundDispatcher`，拿回结果后由 [postNotification] 发系统通知，
 *    随后销毁引擎。
 */
export class RssBackgroundRunner {
  private static runningEngine: FlutterEngine | null = null;

  static async run(context: common.Context): Promise<void> {
    const mainEngine: FlutterEngine | null = RssBackgroundPlugin.getMainEngine();
    if (mainEngine != null) {
      hilog.info(0x0000, TAG, 'check delegated to main isolate');
      const result: Map<Object, Object> | null = await RssBackgroundRunner.invokeCheck(
        mainEngine.getDartExecutor().getBinaryMessenger(),
        MAIN_CHECK_TIMEOUT_MS,
      );
      if (result != null) {
        await RssBackgroundRunner.postNotification(context, result);
      }
      return;
    }

    const engine: FlutterEngine | null = RssBackgroundRunner.startHeadlessEngine(context);
    if (engine == null) {
      return;
    }
    RssBackgroundRunner.runningEngine = engine;
    try {
      const result: Map<Object, Object> | null = await RssBackgroundRunner.invokeCheck(
        engine.getDartExecutor().getBinaryMessenger(),
        HEADLESS_CHECK_TIMEOUT_MS,
      );
      if (result != null) {
        await RssBackgroundRunner.postNotification(context, result);
      }
    } finally {
      RssBackgroundRunner.runningEngine = null;
      try {
        await engine.destroyAsync();
      } catch (e) {
        hilog.warn(0x0000, TAG, 'engine destroy failed');
      }
    }
  }

  /** 系统要求停止本次任务：直接销毁无界面引擎，已写入的状态保留。 */
  static stop(): void {
    const engine: FlutterEngine | null = RssBackgroundRunner.runningEngine;
    if (engine == null) {
      return;
    }
    RssBackgroundRunner.runningEngine = null;
    try {
      engine.destroy();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'engine destroy failed');
    }
  }

  private static startHeadlessEngine(context: common.Context): FlutterEngine | null {
    try {
      const engine: FlutterEngine = new FlutterEngine(context, null, null, null);
      engine.init(context, null, false);
      // 只挂检测必需的数据类插件：不注册全量插件清单，避免无关插件依赖界面上下文。
      engine.getPlugins()?.add(new SharedPreferencesOhosPlugin());
      engine.getPlugins()?.add(new PathProviderPlugin());
      // 检测互斥锁：后台引擎也要取（schedule 等只属于主 isolate）。
      new RssLockChannel(engine.getDartExecutor().getBinaryMessenger());
      const entrypoint: DartEntrypoint = DartEntrypoint.createDefault();
      entrypoint.dartEntrypointFunctionName = 'rssBackgroundDispatcher';
      engine.getDartExecutor().executeDartEntrypoint(entrypoint);
      hilog.info(0x0000, TAG, 'headless engine started');
      return engine;
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, TAG, 'start headless engine failed: %{public}s', err.message);
      return null;
    }
  }

  private static invokeCheck(
    messenger: BinaryMessenger,
    timeoutMs: number,
  ): Promise<Map<Object, Object> | null> {
    return new Promise<Map<Object, Object> | null>((resolve: (value: Map<Object, Object> | null) => void) => {
      let settled: boolean = false;
      let timer: number = -1;
      const finish = (value: Map<Object, Object> | null): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer >= 0) {
          clearTimeout(timer);
        }
        resolve(value);
      };
      timer = setTimeout((): void => {
        hilog.warn(0x0000, TAG, 'runCheck timeout');
        finish(null);
      }, timeoutMs);
      const args: Map<string, Object> = new Map<string, Object>();
      args.set('budgetMs', CHECK_BUDGET_MS);
      args.set('reason', 'periodic');
      try {
        const channel: MethodChannel =
          new MethodChannel(messenger, TASK_CHANNEL);
        channel.invokeMethod('runCheck', args, {
          success: (raw: Any): void => {
            finish(raw == null ? null : raw as Map<Object, Object>);
          },
          error: (code: string, message: string, details: Any): void => {
            hilog.warn(0x0000, TAG, 'runCheck error %{public}s %{public}s', code, message);
            finish(null);
          },
          notImplemented: (): void => {
            hilog.warn(0x0000, TAG, 'runCheck not implemented');
            finish(null);
          },
        });
      } catch (e) {
        const err = e as BusinessError;
        hilog.error(0x0000, TAG, 'invoke runCheck failed: %{public}s', err.message);
        finish(null);
      }
    });
  }

  /**
   * 发系统通知。
   *
   * 文案（标题 / 逐行条目 / 汇总 / 跳转目标）全部来自 Dart，原生不参与本地化。
   * 点击回到 EntryAbility，沿用桌面卡片的 `nexhub_card_route` 参数，由 Dart 打开订阅页。
   */
  private static async postNotification(
    context: common.Context,
    result: Map<Object, Object>,
  ): Promise<void> {
    const count: number = RssBackgroundRunner.numberOf(result.get('newCount'));
    if (count <= 0) {
      return;
    }
    if (result.get('notificationShown') == true) {
      return;
    }
    const rawContent: Object | undefined = result.get('notification');
    if (rawContent == undefined || rawContent == null) {
      return;
    }
    const content: Map<Object, Object> = rawContent as Map<Object, Object>;
    const title: string = RssBackgroundRunner.str(content.get('title'));
    if (title.length == 0) {
      return;
    }
    const body: string = RssBackgroundRunner.str(content.get('body'));
    const summary: string = RssBackgroundRunner.str(content.get('summaryText'));
    const route: string = RssBackgroundRunner.str(content.get('route'));
    const lines: Array<string> = RssBackgroundRunner.strList(content.get('lines'));

    try {
      // 槽位不手动创建：发布指定 notificationSlotType 时系统会自动建对应类型的
      // 槽位（服务提醒 = LEVEL_DEFAULT：状态栏图标 + 提示音，与安卓 DEFAULT 渠
      // 道同档）。
      const agent: WantAgent = await RssBackgroundRunner.notificationWantAgent(route);
      const notificationContent: notificationManager.NotificationContent =
        lines.length > 0
          ? {
            notificationContentType:
            notificationManager.ContentType.NOTIFICATION_CONTENT_MULTILINE,
            multiLine: {
              title: title,
              text: body,
              briefText: summary.length > 0 ? summary : body,
              longTitle: title,
              lines: lines,
            },
          }
          : {
            notificationContentType:
            notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: {
              title: title,
              text: body,
              additionalText: summary,
            },
          };
      const request: notificationManager.NotificationRequest = {
        id: NOTIFICATION_ID,
        content: notificationContent,
        // 服务提醒（LEVEL_DEFAULT）：状态栏图标 + 提示音，与安卓 DEFAULT 渠道同档。
        notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
        wantAgent: agent,
      };
      await notificationManager.publish(request);
      hilog.info(0x0000, TAG, 'notification published lines=%{public}d', lines.length);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0000, TAG, 'publish failed: %{public}s', err.message);
    }
  }

  /** 点击通知拉起 EntryAbility，并带上跳转目标（与桌面卡片同款参数）。 */
  private static async notificationWantAgent(route: string): Promise<WantAgent> {
    const bundleName: string = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).name;
    const parameters: Record<string, Object> = {};
    parameters['nexhub_card_route'] = route;
    const want: Want = {
      bundleName: bundleName,
      abilityName: 'EntryAbility',
      parameters: parameters,
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    return await wantAgent.getWantAgent(info);
  }

  private static numberOf(value: Object | undefined): number {
    return typeof value === 'number' ? value as number : 0;
  }

  private static str(value: Object | undefined): string {
    return typeof value === 'string' ? value as string : '';
  }

  private static strList(value: Object | undefined): Array<string> {
    const list: Array<string> = [];
    if (value == undefined || value == null) {
      return list;
    }
    try {
      (value as Array<Object>).forEach((item: Object) => {
        if (typeof item === 'string') {
          list.push(item as string);
        }
      });
    } catch (e) {
      // 不是数组：当作没有逐行条目。
    }
    return list;
  }
}
