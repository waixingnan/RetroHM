/*
 * pages/component/GamepadPlaceholder.ets —— 封面占位（手柄图标）
 * 职责：帧封面加载为纯黑/纯白（或解码失败）时替代显示，
 *       浅蓝底 + 底部导航同款游戏手柄符号（sys.symbol.gamecontroller），
 *       宽高比 3:4，与游戏详情页/网格卡片封面比例对齐。
 */

@ComponentV2
export struct GamepadPlaceholder {
  /** 占位方块宽度（vp）：列表 44，网格卡片按卡片尺寸传入；高度按 3:4 自动 */
  @Param boxSize: number = 44;

  build() {
    Column() {
      SymbolGlyph($r('sys.symbol.gamecontroller'))
        .fontSize(this.boxSize * 0.45)
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.accent_primary')])
    }
    .width(this.boxSize)
    .aspectRatio(0.75)
    .borderRadius(this.boxSize * 0.27)
    .backgroundColor($r('app.color.gamepad_placeholder_bg'))
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }
}
