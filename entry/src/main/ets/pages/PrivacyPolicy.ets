/*
 * pages/PrivacyPolicy.ets —— 隐私政策页（Navigation 子页，路由表 name=PrivacyPolicy）
 * 职责：本地静态渲染《拾光模拟器隐私协议》（单机版：不联网、不收集任何个人信息）。
 * 【单机版改造】原以 Web 组件在线加载应用市场「隐私声明托管服务」隐私政策页面的实现
 * 已整体屏蔽（见下方各处块注释），恢复联网版时取消注释并移除本地静态渲染部分即可。
 */

// 【单机版改造】Web 在线加载依赖整体屏蔽，恢复联网版时取消注释
/*
import { webview } from '@kit.ArkWeb';
import { privacyManager } from '@kit.AppGalleryKit';
*/

/** 降级隐私声明链接（AGC 隐私声明托管服务生成，与标准化隐私弹窗内容一致） */
// 【单机版改造】在线链接随 Web 实现一并屏蔽（已同步 AGC 后台最新协议 agreementId）
// const FALLBACK_PRIVACY_URL = 'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2097781944975629056';

/** PrivacySection —— 协议章节（章节标题 + 段落列表） */
interface PrivacySection {
  title: string;
  paragraphs: string[];
}

/** 协议生效日期（与 AGC「隐私声明托管」后台修订发布后的生效日期保持一致） */
const PRIVACY_EFFECTIVE_DATE: string = '2026年11月30日';

/** 协议引言 */
const PRIVACY_INTRO: string =
  '欢迎使用拾光模拟器（以下简称“本应用”）。我们深知个人信息对您的重要性，将以高度审慎的义务对待您的信息。'
  + '本协议向您说明本应用收集、使用、存储和保护信息的方式。'
  + '本应用为单机应用，不连接互联网，不上传、不共享您的任何信息。';

/** 协议章节（单机版；内容与 AGC「隐私声明托管」后台「拾光模拟器单击版」协议保持同源一致） */
const PRIVACY_SECTIONS: PrivacySection[] = [
  {
    title: '1. 信息的收集',
    paragraphs: [
      '为实现游戏功能，在获取您的同意后，本应用会在后台运行时收集必要的「应用设置信息」'
      + '（如震动反馈档位、主题模式、画面滤镜等偏好设置）。',
      '上述信息仅保存在您设备的本地存储空间中，不会上传至任何服务器，也不会与您的个人身份关联。'
      + '除此之外，本应用不收集其他任何个人信息。',
      '应用运行过程中产生的其他数据（包括您导入的游戏文件、游戏存档、收藏记录与封面缓存）'
      + '均仅保存在您设备的本地存储空间中。',
    ],
  },
  {
    title: '2. 设备权限的使用',
    paragraphs: [
      '为实现相应功能，本应用仅申请以下权限：',
      '震动权限（ohos.permission.VIBRATE）：用于游戏按键的震动反馈。',
      '除此之外，本应用未申请其他敏感权限（如位置、通讯录、麦克风、相机等）。'
      + '当您通过系统文件选择器或相册选择器主动选择文件、图片时，访问权限由系统在本次操作中临时授予，'
      + '本应用无法读取您未主动选择的内容。',
    ],
  },
  {
    title: '3. 第三方共享、委托处理与转让',
    paragraphs: [
      '本应用不向任何第三方共享、委托处理或转让您的个人信息，也不参与任何形式的个人信息交易。',
    ],
  },
  {
    title: '4. 第三方 SDK',
    paragraphs: [
      '本应用未接入任何第三方 SDK，不包含广告、统计分析、消息推送等组件。',
    ],
  },
  {
    title: '5. 信息的管理',
    paragraphs: [
      '对于本应用收集的应用设置信息，您可以随时在应用内修改相应设置项（如震动反馈、主题模式、画面滤镜等）。',
      '对于存储在设备本地的应用数据，您可通过以下方式自主管理：',
      '在应用内删除游戏、存档或收藏记录；',
      '通过系统“设置 > 应用和服务 > 应用管理”清除应用数据或卸载本应用，'
      + '即可一次性删除存储在本机的全部数据。',
    ],
  },
  {
    title: '6. 数据存储',
    paragraphs: [
      '您的全部数据仅存储于设备本地的应用沙箱目录中，存储地点为中国境内（设备本体），'
      + '不涉及数据跨境传输，不上传云端服务器。卸载应用后，本地数据将被系统自动清除。',
    ],
  },
  {
    title: '7. 未成年人保护',
    paragraphs: [
      '本应用高度重视未成年人个人信息的保护，严格遵守未成年人保护相关法律法规。'
      + '本应用仅在本地存储必要的应用设置信息，不提供任何需要真实身份信息的付费或社交功能，未成年人可放心使用。'
      + '若您是未成年人的监护人，对使用本应用有任何疑问，可通过本协议第 8 条的联系方式与我们联系。',
    ],
  },
  {
    title: '8. 联系方式',
    paragraphs: [
      '如您对本协议或个人信息保护有任何疑问、意见或建议，可通过以下方式联系我们：',
      '电子邮箱：zhuqinghua_9@163.com',
      '责任主体：朱庆华',
      '一般情况下，我们将在收到您的反馈后 15 个工作日内予以回复。',
    ],
  },
  {
    title: '9. 协议的生效与更新',
    paragraphs: [
      `本协议自 ${PRIVACY_EFFECTIVE_DATE} 起生效。`
      + '若协议内容发生变更，我们将随应用版本更新向您展示修订后的协议文本。',
    ],
  },
];

/** 路由表 buildMethod（router_map.json → PrivacyPolicyBuilder） */
@Builder
export function PrivacyPolicyBuilder() {
  PrivacyPolicy()
}

@ComponentV2
struct PrivacyPolicy {
  // 【单机版改造】Web 在线加载实现整体屏蔽，恢复联网版时取消注释
  /*
  // 隐私声明链接（aboutToAppear 同步解析，build 前就绪）
  @Local privacyUrl: string = '';
  private webController: webview.WebviewController = new webview.WebviewController();

  // 查询隐私声明链接：优先隐私管理服务，查询失败降级 AGC 托管链接
  private resolvePrivacyUrl(): string {
    try {
      const mgmtInfo: privacyManager.AppPrivacyMgmtInfo = privacyManager.getAppPrivacyMgmtInfo();
      const links: privacyManager.AppPrivacyLink[] = mgmtInfo.privacyInfo;
      for (const link of links) {
        if (link.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK) {
          return link.url;
        }
      }
    } catch (error) {
      // 未接入隐私托管/未上架等场景查询失败：使用降级链接
    }
    return FALLBACK_PRIVACY_URL;
  }

  aboutToAppear(): void {
    this.privacyUrl = this.resolvePrivacyUrl();
  }
  */

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 20 }) {
          // ---------- 标题与生效日期 ----------
          Column({ space: 8 }) {
            Text('拾光模拟器隐私协议')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text(`生效日期：${PRIVACY_EFFECTIVE_DATE}`)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)

          // ---------- 引言 ----------
          Text(PRIVACY_INTRO)
            .fontSize(14)
            .lineHeight(22)
            .fontColor($r('app.color.text_primary'))
            .width('100%')

          // ---------- 协议章节 ----------
          ForEach(PRIVACY_SECTIONS, (section: PrivacySection) => {
            Column({ space: 8 }) {
              Text(section.title)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
              ForEach(section.paragraphs, (paragraphText: string) => {
                Text(paragraphText)
                  .fontSize(14)
                  .lineHeight(22)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
              }, (paragraphText: string) => paragraphText)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (section: PrivacySection) => section.title)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12, bottom: 32 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')

      // 【单机版改造】原 Web 在线加载实现，恢复联网版时取消注释并移除上方本地静态渲染部分
      /*
      Web({ src: this.privacyUrl, controller: this.webController })
        .width('100%')
        .height('100%')
      */
    }
    .title('隐私政策')
    .backgroundColor($r('app.color.page_background'))
  }
}
