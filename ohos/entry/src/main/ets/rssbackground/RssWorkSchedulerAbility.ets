import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import hilog from '@ohos.hilog';
import { RssBackgroundRunner } from './RssBackgroundRunner';

const TAG: string = 'NexHubRssWork';

/**
 * 鸿蒙延迟任务（workScheduler）的托管扩展。
 *
 * 只负责两件事：系统到点后启动一次 RSS 检测（见 RssBackgroundRunner），
 * 以及系统要求停止时中止（销毁无界面引擎）。执行时机与频率由系统统一调度，
 * 比设定间隔晚或当天被限次都属正常——回前台时 Dart 侧还会补查一次。
 */
export default class RssWorkSchedulerAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'work start id=%{public}d', work.workId);
    RssBackgroundRunner.run(this.context).catch((e: BusinessError) => {
      hilog.error(0x0000, TAG, 'rss background check failed: %{public}s', e.message);
    });
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'work stop id=%{public}d', work.workId);
    RssBackgroundRunner.stop();
  }
}
