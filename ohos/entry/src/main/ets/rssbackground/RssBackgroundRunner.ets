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

/**
 * 主 isolate / 无界面引擎的等待上限。
 *
 * 鸿蒙延迟任务单次执行时长由系统限制（超时会被 `onWorkStop` 打断、引擎被
 * 销毁），所以两者都压在系统上限之内：主 isolate 通常秒回，给 60 秒足够；
 * 无界面引擎要算上引擎启动 + 60 秒检测预算。
 */
const MAIN_CHECK_TIMEOUT_MS: number = 60 * 1000;
const HEADLESS_CHECK_TIMEOUT_MS: number = 100 * 1000;

/**
 * 等 Dart 侧注册通道 handler 的最长时间。
 *
 * 无界面引擎的 `executeDartEntrypoint` 只是把 Dart 排进队列，Dart 真正跑起来
 * 并把 `runCheck` 的 handler 挂上通道要几百毫秒到几秒。这段时间下发消息只会
 * 收到 `notImplemented`；若把它当检测结果，后台检测就永远拿不到结果、一次
 * 通知都发不出来。
 */
const DART_READY_WAIT_MS: number = 45 * 1000;

/** 未就绪时的重试间隔。 */
const DART_READY_RETRY_MS: number = 250;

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

  /**
   * 下发一次检测并等结果。
   *
   * Dart 侧还没就绪（引擎刚拉起、handler 未注册）时按 [DART_READY_RETRY_MS]
   * 重试，直到拿到结果或超过 [DART_READY_WAIT_MS]；不把 `notImplemented`
   * 当成「没有新内容」，否则无界面引擎跑出来的检测结果会被整份丢掉。
   */
  private static invokeCheck(
    messenger: BinaryMessenger,
    timeoutMs: number,
  ): Promise<Map<Object, Object> | null> {
    return new Promise<Map<Object, Object> | null>((resolve: (value: Map<Object, Object> | null) => void) => {
      let settled: boolean = false;
      let timer: number = -1;
      let retryTimer: number = -1;
      const readyDeadline: number = Date.now() + DART_READY_WAIT_MS;
      const finish = (value: Map<Object, Object> | null): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer >= 0) {
          clearTimeout(timer);
        }
        if (retryTimer >= 0) {
          clearTimeout(retryTimer);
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
      const attempt = (): void => {
        if (settled) {
          return;
        }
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
              // Dart 还没挂 handler：这一轮不算数，等一会儿再试。
              if (Date.now() >= readyDeadline) {
                hilog.warn(0x0000, TAG, 'runCheck never reached Dart (isolate not ready)');
                finish(null);
                return;
              }
              retryTimer = setTimeout(attempt, DART_READY_RETRY_MS);
            },
          });
        } catch (e) {
          const err = e as BusinessError;
          hilog.error(0x0000, TAG, 'invoke runCheck failed: %{public}s', err.message);
          finish(null);
        }
      };
      attempt();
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
