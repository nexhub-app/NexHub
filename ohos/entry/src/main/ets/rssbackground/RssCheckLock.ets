import {
  BinaryMessenger,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  Any
} from '@ohos/flutter_ohos';
import hilog from '@ohos.hilog';

const TAG: string = 'NexHubRssLock';
const CHANNEL: string = 'nexhub/rss_background';

/** 持有者卡死超过 5 分钟视为失效，防泄漏（与安卓侧同口径）。 */
const STALE_MS: number = 5 * 60 * 1000;

interface RssLockWaiter {
  token: string;
  timer: number;
  resolve: (ok: boolean) => void;
}

/**
 * 进程级检测互斥锁。
 *
 * 主 isolate 与后台扩展里的无界面引擎跑在同一个应用进程、同一套 ArkTS 运行时，
 * 静态状态天然共享。冷启动恰好撞上一次后台检测时，两个 Dart isolate 会同时写
 * 同一份订阅状态，靠这把锁保证同一时刻只有一方在写。
 *
 * 等待者超过 timeout 未拿到锁会得到 false（后台检测按「让路」处理）。
 */
export class RssCheckLock {
  private static holder: string | null = null;
  private static heldAt: number = 0;
  private static waiters: Array<RssLockWaiter> = [];

  static acquire(token: string, timeoutMs: number): Promise<boolean> {
    const now: number = Date.now();
    const current: string | null = RssCheckLock.holder;
    if (current == null || current == token || now - RssCheckLock.heldAt > STALE_MS) {
      RssCheckLock.holder = token;
      RssCheckLock.heldAt = now;
      RssCheckLock.grantWaiters();
      return Promise.resolve(true);
    }
    const timeout: number = Math.max(0, Math.min(Math.trunc(timeoutMs), 120000));
    if (timeout == 0) {
      return Promise.resolve(false);
    }
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      const waiter: RssLockWaiter = {
        token: token,
        timer: -1,
        resolve: resolve,
      };
      waiter.timer = setTimeout((): void => {
        const index: number = RssCheckLock.waiters.indexOf(waiter);
        if (index >= 0) {
          RssCheckLock.waiters.splice(index, 1);
        }
        hilog.warn(0x0000, TAG, 'lock wait timeout');
        resolve(false);
      }, timeout);
      RssCheckLock.waiters.push(waiter);
    });
  }

  static release(token: string): void {
    if (RssCheckLock.holder != token) {
      return;
    }
    RssCheckLock.holder = null;
    RssCheckLock.grantWaiters();
  }

  private static grantWaiters(): void {
    while (RssCheckLock.holder == null && RssCheckLock.waiters.length > 0) {
      const next: RssLockWaiter | undefined = RssCheckLock.waiters.shift();
      if (next == undefined) {
        return;
      }
      clearTimeout(next.timer);
      RssCheckLock.holder = next.token;
      RssCheckLock.heldAt = Date.now();
      next.resolve(true);
    }
  }
}

/**
 * 无界面后台引擎上的锁通道。
 *
 * 后台引擎只挂检测必需的数据插件，不注册全量插件清单；但它自己也要取锁，
 * 所以单独把 `lock` / `unlock` 挂上去（schedule 等只属于主 isolate）。
 */
export class RssLockChannel implements MethodCallHandler {
  private channel: MethodChannel;

  constructor(messenger: BinaryMessenger) {
    this.channel = new MethodChannel(messenger, CHANNEL);
    this.channel.setMethodCallHandler(this);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method == 'lock') {
      const rawToken: Any = call.argument('token');
      const token: string = typeof rawToken === 'string' ? rawToken as string : '';
      const rawTimeout: Any = call.argument('timeoutMs');
      const timeout: number =
        typeof rawTimeout === 'number' ? rawTimeout as number : 0;
      if (token.length == 0) {
        result.success(false);
        return;
      }
      RssCheckLock.acquire(token, timeout).then((ok: boolean) => {
        result.success(ok);
      });
      return;
    }
    if (call.method == 'unlock') {
      const rawToken: Any = call.argument('token');
      const token: string = typeof rawToken === 'string' ? rawToken as string : '';
      RssCheckLock.release(token);
      result.success(null);
      return;
    }
    result.notImplemented();
  }
}
