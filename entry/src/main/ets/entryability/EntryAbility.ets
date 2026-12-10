/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { AbilityConstant, ConfigurationConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { loadAppSettings, applyThemeMode, applyAppLanguage } from '../common/AppSettingsUtil';
import { applyStatusBarColor } from '../common/StatusBarUtil';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err.code));
        return;
      }
      // 窗口保持系统默认布局（内容自动避让状态栏/导航条）：
      // 普通子页面（NavDestination 系统标题栏）由此自动避让状态栏；
      // 沉浸页面（Index/GameDetail）由 Hds 组件 ignoreLayoutSafeArea
      // 组件级延伸到状态栏区域（配合透明状态栏），无需窗口级全屏。
      // 游戏页（Game）进入时自行切换全屏布局并隐藏系统栏。
      // 页面加载完成后，按持久化设置恢复深浅色模式（setColorMode 须在页面加载后调用）
      const settings = loadAppSettings(this.context.filesDir);
      applyThemeMode(this.context.getApplicationContext(), settings.themeMode);
      applyAppLanguage(settings.language);
      // 状态栏内容色（时间/电量图标）与正文主色一致（需在主题模式应用后读取资源颜色）
      applyStatusBarColor(this.context);
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    // 系统深浅色/语言等变化（主题为"跟随系统"时深浅色切换需重刷状态栏颜色）
    applyStatusBarColor(this.context);
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}