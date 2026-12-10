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

/** PrivacySection —— 协议章节（章节标题 + 段落列表；文案走多语言资源） */
interface PrivacySection {
  title: ResourceStr;
  paragraphs: ResourceStr[];
}

/** 协议生效日期（与 AGC「隐私声明托管」后台修订发布后的生效日期保持一致） */
const PRIVACY_EFFECTIVE_DATE: string = '2026-11-30';

/** 协议章节（单机版本地静态渲染；内容与 AGC「隐私声明托管」后台协议保持同源一致） */
const PRIVACY_SECTIONS: PrivacySection[] = [
  {
    title: $r('app.string.privacy_sec1_title'),
    paragraphs: [
      $r('app.string.privacy_sec1_p1'),
      $r('app.string.privacy_sec1_p2'),
      $r('app.string.privacy_sec1_p3'),
    ],
  },
  {
    title: $r('app.string.privacy_sec2_title'),
    paragraphs: [
      $r('app.string.privacy_sec2_p1'),
      $r('app.string.privacy_sec2_p2'),
      $r('app.string.privacy_sec2_p3'),
    ],
  },
  {
    title: $r('app.string.privacy_sec3_title'),
    paragraphs: [
      $r('app.string.privacy_sec3_p1'),
    ],
  },
  {
    title: $r('app.string.privacy_sec4_title'),
    paragraphs: [
      $r('app.string.privacy_sec4_p1'),
    ],
  },
  {
    title: $r('app.string.privacy_sec5_title'),
    paragraphs: [
      $r('app.string.privacy_sec5_p1'),
      $r('app.string.privacy_sec5_p2'),
      $r('app.string.privacy_sec5_p3'),
      $r('app.string.privacy_sec5_p4'),
    ],
  },
  {
    title: $r('app.string.privacy_sec6_title'),
    paragraphs: [
      $r('app.string.privacy_sec6_p1'),
    ],
  },
  {
    title: $r('app.string.privacy_sec7_title'),
    paragraphs: [
      $r('app.string.privacy_sec7_p1'),
    ],
  },
  {
    title: $r('app.string.privacy_sec8_title'),
    paragraphs: [
      $r('app.string.privacy_sec8_p1'),
      $r('app.string.privacy_sec8_p2'),
      $r('app.string.privacy_sec8_p3'),
      $r('app.string.privacy_sec8_p4'),
    ],
  },
  {
    title: $r('app.string.privacy_sec9_title'),
    paragraphs: [
      $r('app.string.privacy_sec9_p1'),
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
            Text($r('app.string.privacy_local_title'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.privacy_local_effective', PRIVACY_EFFECTIVE_DATE))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)

          // ---------- 引言 ----------
          Text($r('app.string.privacy_local_intro'))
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
              ForEach(section.paragraphs, (paragraphText: ResourceStr) => {
                Text(paragraphText)
                  .fontSize(14)
                  .lineHeight(22)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
              }, (paragraphText: ResourceStr, index: number) => index.toString())
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (section: PrivacySection, index: number) => index.toString())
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
    .title($r('app.string.privacy_title'))
    .backgroundColor($r('app.color.page_background'))
  }
}
