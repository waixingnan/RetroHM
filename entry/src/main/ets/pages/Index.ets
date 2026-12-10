/*
 * pages/Index.ets —— 主界面宿主页
 * 职责：
 *   1. 持有共享状态（ROM 列表、收藏名单、游戏页布局偏好）并负责扫描、导入、删除、收藏等数据操作；
 *   2. 沉浸光感主界面（参考 Spatialization 官方示例）：HdsNavigation MINI 标题栏
 *      （GRADIENT_BLUR 滚动渐变模糊 + ADAPTIVE 自适应材质，标题随页签切换，
 *      游戏页带「切换布局/导入」菜单）+ HdsTabs 悬浮磨砂胶囊底部页签栏
 *      （游戏 / 收藏 / 我的，页面实现分别在 pages/tab/ 下三个文件）；
 *   3. 「导入」直接打开系统文档选择器选择文件（免权限，可多选）：
 *      - zip 压缩包：自动解压提取其中的 ROM 导入；
 *      - 支持的 ROM 格式：直接导入；
 *      - 其他格式：弹窗提示不支持；
 *   4. 点击 ROM 跳转 GameDetail 详情页（存档/设置/信息/开始游戏）。
 */

// NAPI 宿主模块：核心清单来自原生侧静态注册表
import retrohost from 'libretrohost.so';
// 文档选择器与文件 IO（免权限访问用户选择的文件）
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { zlib, commonEventManager, BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { promptAction, SymbolGlyphModifier } from '@kit.ArkUI';
import {
  HdsNavigation,
  HdsNavigationMenuContentOptions,
  HdsNavigationTitleMode,
  HdsTabs,
  HdsTabsController,
  hdsMaterial,
  IconStyleMode,
  ScrollEffectType as HdsScrollEffectType,
} from '@kit.UIDesignKit';
import { RomEntry, isSupportedRom, loadCustomDisplayNames, loadCustomRomAliases, removeCustomRomAlias, scanRomEntries } from '../common/RomLibraryUtil';
import { deleteRomWithSaves, extensionOf } from '../common/GameUtil';
import { loadFavoriteNames, saveFavoriteNames, isFavorite } from '../common/FavoriteUtil';
import {
  FREE_IMPORT_LIMIT,
  MEMBERSHIP_DISABLED,
  isDevUnlocked,
  loadLocalMembership,
  restoreMembership,
  saveLocalMembership,
} from '../common/MemberUtil';
import { loadAppSettings, saveAppSettings } from '../common/AppSettingsUtil';
import { GameTab } from './tab/GameTab';
import { FavoritesTab } from './tab/FavoritesTab';
import { MineTab } from './tab/MineTab';
import { GameDetailParam } from './GameDetail';
import { MemberSheet } from './component/MemberSheet';
import {
  applyStatusBarColor,
  getSafeAreaInsets,
  SafeAreaInsets,
  setStatusBarTransparent,
} from '../common/StatusBarUtil';

/** PrivacyEventRaw —— 隐私弹框签署结果公共事件携带数据（JSON） */
interface PrivacyEventRaw {
  resultType?: number; // 1：同意完整模式 0：未同意
  appIndex?: number; // 分身索引
}

@Entry
@ComponentV2
struct Index {
  // ROM 列表（导入/删除后刷新）
  @Local romList: RomEntry[] = [];
  // 导入中标志：防止重复打开选择器
  @Local importing: boolean = false;
  // 导入进度弹窗 ID（openCustomDialog 打开；<0 表示未打开，仅「取消」可使其关闭）
  private importDialogId: number = -1;
  // 导入进度百分比（0-100，按本次所选文件数计）
  @Local importProgress: number = 0;
  // 正在导入的文件名（弹窗内提示当前处理到哪个文件）
  @Local importProgressName: string = '';
  // 用户点击「取消」：当前文件处理完成后中断批量导入（已导入的保留）
  @Local importCancelled: boolean = false;
  // 收藏的 ROM 文件名列表（与 romList 联动过滤展示）
  @Local favoriteNames: string[] = [];
  // 底部导航当前页索引（0 游戏 / 1 收藏 / 2 我的）
  @Local currentTabIndex: number = 0;
  // 沉浸式全屏布局下需避让的系统栏高度（状态栏/底部手势条，vp；内容 padding 避让）
  @Local safeTop: number = 0;
  @Local safeBottom: number = 0;
  // 游戏页展示方式：'list' 列表 | 'grid' 网格（卡片式大海报）；标题栏菜单切换并持久化
  @Local gameDisplayMode: string = 'list';
  // 终身会员标记（本地缓存；购买成功或恢复后置为 true）
  @Local isMember: boolean = false;
  // 会员购买半模态弹层显隐
  @Local showMemberSheet: boolean = false;
  // 是否已同意应用市场标准化隐私声明（云侧签署状态）
  private privacyConsented: boolean = false;
  // 隐私弹框签署结果公共事件订阅者（未同意时订阅，同意后退订）
  private privacySubscriber: commonEventManager.CommonEventSubscriber | undefined = undefined;
  // Navigation 路由栈（承载首页容器，供后续 NavDestination 扩展）
  private navPathStack: NavPathStack = new NavPathStack();
  // 内容区 HdsTabs 控制器（底部悬浮页签栏切换）
  private tabsController: HdsTabsController = new HdsTabsController();
  /** 列表刷新合并定时器（-1 表示空闲） */
  private romRefreshTimerId: number = -1;
  // 底部悬浮页签栏样式（SymbolGlyph 图标 + 文字，选中高亮）
  private tabsBar: BottomTabBarStyle[] = [
    new BottomTabBarStyle({
      normal: new SymbolGlyphModifier($r('sys.symbol.gamecontroller'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.text_secondary')]),
      selected: new SymbolGlyphModifier($r('sys.symbol.gamecontroller'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.accent_primary')]),
    }, $r('app.string.index_tab_game'))
      .labelStyle({
        unselectedColor: $r('app.color.text_secondary'),
        selectedColor: $r('app.color.accent_primary'),
      }),
    new BottomTabBarStyle({
      normal: new SymbolGlyphModifier($r('sys.symbol.star'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.text_secondary')]),
      selected: new SymbolGlyphModifier($r('sys.symbol.star'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.accent_primary')]),
    }, $r('app.string.index_tab_favorites'))
      .labelStyle({
        unselectedColor: $r('app.color.text_secondary'),
        selectedColor: $r('app.color.accent_primary'),
      }),
    new BottomTabBarStyle({
      normal: new SymbolGlyphModifier($r('sys.symbol.person'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.text_secondary')]),
      selected: new SymbolGlyphModifier($r('sys.symbol.person'))
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .fontColor([$r('app.color.accent_primary')]),
    }, $r('app.string.index_tab_mine'))
      .labelStyle({
        unselectedColor: $r('app.color.text_secondary'),
        selectedColor: $r('app.color.accent_primary'),
      }),
  ];
  // 各页签滚动控制器（绑定给 Hds 标题栏滚动联动：滚动渐变模糊浮现）
  private gameScrollers: Scroller[] = [new Scroller(), new Scroller(), new Scroller(), new Scroller(), new Scroller()];
  private favScroller: Scroller = new Scroller();
  private mineScroller: Scroller = new Scroller();

  /** 标题栏当前标题（随页签切换） */
  private currentTitle(): ResourceStr {
    if (this.currentTabIndex === 1) {
      return $r('app.string.favtab_title');
    }
    if (this.currentTabIndex === 2) {
      return $r('app.string.mine_title');
    }
    return $r('app.string.gametab_title');
  }

  /** 标题栏菜单（游戏页：切换布局 + 导入；其余页签无菜单） */
  private buildMenus(): HdsNavigationMenuContentOptions {
    if (this.currentTabIndex !== 0) {
      return { value: [] };
    }
    return {
      value: [
        {
          content: {
            label: $r('app.string.index_menu_toggle_display'),
            // 图标显示点击后将切换到的布局：列表态显示九宫格、网格态显示列表条
            icon: this.gameDisplayMode === 'grid' ? $r('sys.symbol.list_bullet') : $r('sys.symbol.square_grid_2x2'),
            type: IconStyleMode.NORMAL,
            action: () => {
              this.toggleGameDisplayMode();
            },
          },
        },
        {
          content: {
            label: $r('app.string.index_menu_import'),
            icon: $r('sys.symbol.plus'),
            type: IconStyleMode.NORMAL,
            action: () => {
              this.importRomByFile();
            },
          },
        },
      ],
    };
  }

  /** 切换游戏页列表/网格布局并持久化（app_settings.json 的 gameDisplayMode） */
  private toggleGameDisplayMode(): void {
    this.gameDisplayMode = this.gameDisplayMode === 'grid' ? 'list' : 'grid';
    const filesDir = getContext(this).filesDir;
    const settings = loadAppSettings(filesDir);
    settings.gameDisplayMode = this.gameDisplayMode;
    saveAppSettings(filesDir, settings);
  }

  /** 按当前页签统一应用状态栏样式：全部页签透明状态栏 + 深色图标
   *  （内容经 expandSafeArea 延伸进状态栏区域铺页面底色，滚动自然穿过） */
  private applyTabBarStyle(): void {
    setStatusBarTransparent(getContext(this));
  }

  /** 获取沙箱 files/roms 目录路径（不存在则创建） */
  private romsDir(): string {
    const context = getContext(this);
    const dir = `${context.filesDir}/roms`;
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
    return dir;
  }

  /** 扫描 roms 目录重建列表 */
  private refreshRomList(): void {
    this.romList = scanRomEntries(this.romsDir());
  }

  /** 合并短时间内的多次刷新请求：
   *  详情页 POP 时 Navigation 的 didShow 与页面 onPageShow 会接连触发，
   *  合并为一次目录扫描，避免重复同步 IO。 */
  private requestRomRefresh(): void {
    if (this.romRefreshTimerId >= 0) {
      return;
    }
    this.romRefreshTimerId = setTimeout((): void => {
      this.romRefreshTimerId = -1;
      this.refreshRomList();
    }, 120);
  }

  /** 收藏/取消收藏（立即持久化并提示） */
  private toggleFavorite(rom: RomEntry): void {
    if (isFavorite(this.favoriteNames, rom.name)) {
      this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== rom.name);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_unfavorited') });
    } else {
      this.favoriteNames = this.favoriteNames.concat([rom.name]);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_favorited') });
    }
    saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
  }

  /** 异步拷贝文件（fd→沙箱路径）：fs.copyFile 在 IO 线程执行整个拷贝，
   *  主线程仅发起与收尾，批量导入大文件不冻结 UI */
  private async copyUriToPath(uri: string, destPath: string): Promise<boolean> {
    const srcFile = await fs.open(uri, fs.OpenMode.READ_ONLY);
    try {
      await fs.copyFile(srcFile.fd, destPath);
      return true;
    } finally {
      fs.closeSync(srcFile);
    }
  }

  /** 把用户文件 URI 拷贝进沙箱 roms 目录（异步分块，不阻塞主线程） */
  private async copyRomIntoSandbox(uri: string, fileName: string): Promise<boolean> {
    return this.copyUriToPath(uri, `${this.romsDir()}/${fileName}`);
  }

  /** 弹窗提示不支持的文件（含支持格式说明） */
  private showUnsupportedDialog(unsupported: string[], zipFailed: string[]): void {
    const rm = getContext(this).resourceManager;
    // 文件过多时只展示前 5 个，避免弹窗过长
    const separator = rm.getStringSync($r('app.string.index_name_separator'));
    const brief = (names: string[]): string => names.length > 5
      ? rm.getStringSync($r('app.string.index_files_more'), names.slice(0, 5).join(separator), names.length)
      : names.join(separator);
    let message = '';
    if (unsupported.length > 0) {
      message += `${rm.getStringSync($r('app.string.index_cannot_import'), brief(unsupported))}\n\n`;
    }
    if (zipFailed.length > 0) {
      message += `${rm.getStringSync($r('app.string.index_cannot_extract'), brief(zipFailed))}\n\n`;
    }
    message += rm.getStringSync($r('app.string.index_supported_formats'),
      rm.getStringSync($r('app.string.common_formats_hint')));
    this.getUIContext().showAlertDialog({
      title: $r('app.string.index_unsupported_format_title'),
      message: message,
      confirm: {
        value: $r('app.string.index_got_it'),
        action: () => {
        },
      },
    });
  }

  /**
   * 解压 zip 压缩包并导入其中受支持的 ROM。
   * 返回成功导入的 ROM 数量；压缩包损坏/非 zip 时抛出异常。
   */
  private async extractZipAndImport(uri: string, maxCount: number): Promise<number> {
    const context = getContext(this);
    const workDir = `${context.cacheDir}/rom_import`;
    // 清理上次残留的临时目录（异步删除，避免大目录递归删除阻塞主线程）
    if (fs.accessSync(workDir)) {
      await fs.rmdir(workDir);
    }
    fs.mkdirSync(workDir, true);
    try {
      // 1. 压缩包拷入沙箱（zlib 仅支持沙箱路径；异步分块不阻塞主线程）
      const zipPath = `${workDir}/archive.zip`;
      await this.copyUriToPath(uri, zipPath);
      // 2. 解压到临时目录（保留内部子目录结构）
      // 注意：zlib.decompressFile 要求目标目录必须预先存在（否则报 900002）
      const extractDir = `${workDir}/extracted`;
      fs.mkdirSync(extractDir, true);
      await zlib.decompressFile(zipPath, extractDir);
      // 3. 递归遍历解压产物（recursion 返回以 / 开头的文件相对路径；异步遍历不阻塞主线程）
      const entries: string[] = await fs.listFile(extractDir, { recursion: true });
      // 3a. 普通压缩包：导入其中受支持的单文件 ROM
      let imported = 0;
      for (const entry of entries) {
        if (imported >= maxCount) {
          break; // 达到本次导入上限（免费版剩余名额）
        }
        const baseName = entry.split('/').pop() ?? '';
        if (!isSupportedRom(baseName)) {
          continue;
        }
        if (await this.copyRomIntoSandbox(`${extractDir}${entry}`, baseName)) {
          imported++;
        }
      }
      return imported;
    } finally {
      // 4. 无论成败清理临时目录（异步删除，避免大目录递归删除阻塞主线程）
      if (fs.accessSync(workDir)) {
        await fs.rmdir(workDir);
      }
    }
  }

  /** 会员导入限制是否生效（终身会员或 24 小时开发者临时解锁期内不限制） */
  private memberLimited(): boolean {
    // 【会员收费已屏蔽】不限制导入数量
    if (MEMBERSHIP_DISABLED) {
      return false;
    }
    return !this.isMember && !isDevUnlocked(getContext(this).filesDir);
  }

  /** 打开导入进度弹窗（模态；禁止点击遮罩与返回键关闭，仅「取消」按钮可退出） */
  private openImportProgressDialog(): void {
    this.getUIContext().getPromptAction().openCustomDialog({
      builder: (): void => {
        this.importProgressBuilder();
      },
      isModal: true,
      autoCancel: false,
      alignment: DialogAlignment.Center,
      maskColor: 'rgba(0, 0, 0, 0.4)',
      width: '80%',
      cornerRadius: 16,
      backgroundColor: $r('app.color.card_background'),
      onWillDismiss: (dismissDialogAction: DismissDialogAction) => {
        // 拦截遮罩/返回键等关闭请求：导入进行中弹窗不允许被外部关闭
      },
    }).then((dialogId: number) => {
      this.importDialogId = dialogId;
    }).catch((error: BusinessError) => {
      console.error(`[RetroHM] open import dialog failed: ${error.code} ${error.message}`);
    });
  }

  /** 关闭导入进度弹窗（未打开时静默跳过） */
  private closeImportProgressDialog(): void {
    if (this.importDialogId < 0) {
      return;
    }
    const dialogId = this.importDialogId;
    this.importDialogId = -1;
    this.getUIContext().getPromptAction().closeCustomDialog(dialogId);
  }

  /** 文件导入：用户自由选择任意文件（可多选），zip 自动解压提取，不支持弹窗提示 */
  private async importRomByFile(): Promise<void> {
    // 会员限制生效时最多导入 FREE_IMPORT_LIMIT 个游戏，超出时引导购买会员
    if (this.memberLimited() && this.romList.length >= FREE_IMPORT_LIMIT) {
      this.showMemberSheet = true;
      return;
    }
    if (this.importing) {
      return;
    }
    this.importing = true;
    try {
      const docPicker = new picker.DocumentViewPicker();
      // 不做后缀过滤：显示全部文件，由应用判断扩展名是否支持
      // 限制生效时一次最多只能选剩余免费名额（zip 内部超量另行拦截）；否则不限制
      const maxSelect = this.memberLimited()
        ? Math.max(1, FREE_IMPORT_LIMIT - this.romList.length)
        : 50;
      const uris: string[] = await docPicker.select({ maxSelectNumber: maxSelect });
      if (uris.length === 0) {
        return; // 用户取消选择
      }
      const unsupported: string[] = [];
      const zipFailed: string[] = [];
      const limitReached: string[] = []; // 因免费名额用尽而未导入的文件
      let imported = 0;
      // 限制生效时本次剩余可导入名额（否则不限制）
      let quota = this.memberLimited()
        ? Math.max(0, FREE_IMPORT_LIMIT - this.romList.length)
        : Number.MAX_SAFE_INTEGER;
      // 弹出导入进度弹窗（异步分块拷贝期间 UI 可刷新，遮罩防误操作）
      this.importProgress = 0;
      this.importProgressName = '';
      this.importCancelled = false;
      this.openImportProgressDialog();
      let processed = 0;
      for (const uri of uris) {
        // 用户已点「取消」：当前文件处理完成后中断，剩余文件不再导入
        if (this.importCancelled) {
          break;
        }
        // 从 URI 提取原始文件名（中文文件名需反解码）
        const rawName = uri.split('/').pop() ?? 'rom.bin';
        let fileName = rawName;
        try {
          fileName = decodeURIComponent(rawName);
        } catch (error) {
          // 文件名含非标准转义（如单独的 %）时保留原串，不中断整批导入
        }
        this.importProgressName = fileName;
        const ext = extensionOf(fileName);
        if (ext === 'zip') {
          // zip 压缩包：解压提取其中的 ROM
          if (quota <= 0) {
            limitReached.push(fileName); // 免费名额已用完
          } else {
            try {
              const extracted = await this.extractZipAndImport(uri, quota);
              if (extracted > 0) {
                imported += extracted;
                quota -= extracted;
              } else {
                // 解压成功但压缩包内没有受支持的 ROM：提示不支持，不整包导入
                // （原街机 romset 整包导入逻辑已随 FBNeo 核心一并移除）
                zipFailed.push(fileName);
              }
            } catch (error) {
              const err = error as BusinessError;
              console.error(`[RetroHM] extract zip ${fileName} failed: ${err.code} ${err.message}`);
              zipFailed.push(fileName); // 损坏或非 zip 格式
            }
          }
        } else if (!isSupportedRom(fileName)) {
          unsupported.push(fileName);
        } else if (quota <= 0) {
          limitReached.push(fileName); // 免费名额已用完
        } else {
          // 同名覆盖已有 ROM 时不占用新名额
          const overwrite = fs.accessSync(`${this.romsDir()}/${fileName}`);
          if (await this.copyRomIntoSandbox(uri, fileName)) {
            imported++;
            if (!overwrite) {
              quota--;
            }
          }
        }
        processed++;
        this.importProgress = Math.min(100, Math.ceil(processed * 100 / uris.length));
      }
      this.closeImportProgressDialog(); // 关闭进度弹窗后再展示导入结果
      if (imported > 0) {
        this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_imported_count', imported) });
      }
      if (limitReached.length > 0) {
        // 免费名额用尽：说明未导入的文件并引导升级会员
        this.getUIContext().showAlertDialog({
          title: $r('app.string.index_free_limit_title'),
          message: $r('app.string.index_free_limit_message', FREE_IMPORT_LIMIT, limitReached.length),
          confirm: {
            value: $r('app.string.index_got_it'),
            action: () => {
              this.showMemberSheet = true;
            },
          },
        });
      }
      if (unsupported.length > 0 || zipFailed.length > 0) {
        this.showUnsupportedDialog(unsupported, zipFailed);
      }
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_import_failed', err.message) });
    } finally {
      this.importing = false;
      this.closeImportProgressDialog(); // 异常路径兜底关闭进度弹窗
      this.refreshRomList();
    }
  }

  /** 点击 ROM：跳转 GameDetail 详情页（存档/设置/信息/开始游戏） */
  private openRom(rom: RomEntry): void {
    const detailParam: GameDetailParam = {
      romPath: rom.path,
      romName: rom.name,
      displayName: rom.displayName,
      coreId: rom.coreId,
    };
    this.navPathStack.pushDestination({ name: 'GameDetail', param: detailParam }).catch(() => {
    });
  }

  /** 批量删除游戏（游戏页多选删除）：逐个删除 ROM、电池存档、即时存档、设置，同步移除收藏 */
  private deleteRoms(roms: RomEntry[]): void {
    let deleted = 0;
    const filesDir = getContext(this).filesDir;
    for (const rom of roms) {
      try {
        deleteRomWithSaves(filesDir, rom.path, rom.name);
        removeCustomRomAlias(filesDir, rom.name); // 同步清理展示备注名
        deleted++;
      } catch (error) {
        const err = error as BusinessError;
        console.error(`[RetroHM] delete rom ${rom.name} failed: ${err.code} ${err.message}`);
      }
    }
    const names: Set<string> = new Set<string>();
    for (const rom of roms) {
      names.add(rom.name);
    }
    this.favoriteNames = this.favoriteNames.filter((name: string): boolean => !names.has(name));
    saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
    this.refreshRomList();
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_deleted_games', deleted) });
  }

  /** 删除游戏（二次确认）：ROM 文件、电池存档、即时存档、设置一并删除 */
  private confirmDeleteRom(rom: RomEntry): void {
    this.getUIContext().showAlertDialog({
      title: $r('app.string.index_delete_game_title'),
      message: $r('app.string.index_delete_game_message', rom.name),
      primaryButton: {
        value: $r('app.string.index_cancel'),
        action: () => {
        },
      },
      secondaryButton: {
        value: $r('app.string.index_delete'),
        fontColor: Color.Red,
        action: () => {
          try {
            deleteRomWithSaves(getContext(this).filesDir, rom.path, rom.name);
            // 同步移除收藏记录
            this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== rom.name);
            saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_deleted') });
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.index_delete_failed', err.message) });
          }
          this.refreshRomList();
        },
      },
    });
  }

  /** 从华为账号已购记录恢复会员（卸载重装/换设备找回；未登录、未购买等场景静默） */
  private async restoreMemberFromIap(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const restored = await restoreMembership(context);
    if (restored && !this.isMember) {
      saveLocalMembership(getContext(this).filesDir, true);
      this.isMember = true;
    }
  }

  /** 会员购买半模态弹层内容 */
  /** 导入进度弹窗内容（标题 / 当前文件名 + 百分比 / 线性进度条 / 慢速提示 / 取消按钮） */
  @Builder
  private importProgressBuilder() {
    Column() {
      // 标题
      Text($r('app.string.index_importing_title'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      // 状态行：当前正在导入的文件名 + 右侧百分比（两端对齐）
      Row() {
        Text(this.importProgressName)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`${this.importProgress}%`)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .margin({ top: 14 })
      // 线性进度条（品牌色）
      Progress({
        value: this.importProgress,
        total: 100,
        type: ProgressType.Linear,
      })
        .width('100%')
        .height(6)
        .margin({ top: 10 })
        .color($r('app.color.accent_primary'))
        .backgroundColor($r('app.color.divider_color'))
        .borderRadius(3)
      // 提示：后台运行或锁屏可能变慢
      Text($r('app.string.index_import_slow_hint'))
        .fontSize(12)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 12 })
        .width('100%')
      // 取消：当前文件处理完成后中断批量导入（已导入的保留），弹窗由导入流程结束时统一关闭
      // Button($r('app.string.index_cancel'))
      //   .fontSize(15)
      //   .fontWeight(FontWeight.Medium)
      //   .fontColor($r('app.color.accent_primary'))
      //   .backgroundColor(Color.Transparent)
      //   .height(36)
      //   .margin({ top: 6 })
      //   .onClick(() => {
      //     this.importCancelled = true;
      //   })
    }
    .width('100%')
    .padding(15)
  }

  @Builder
  private memberSheetBuilder() {
    MemberSheet({
      onPurchased: () => {
        this.isMember = true;
        this.showMemberSheet = false;
      },
    })
  }

  /** 查询应用市场云侧隐私声明签署状态：任一协议为「同意完整模式」即视为已同意 */
  private queryPrivacyConsented(): boolean {
    try {
      const results: privacyManager.AppPrivacyResult[] = privacyManager.getAppPrivacyResult();
      for (const item of results) {
        if (item.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) {
          return true;
        }
      }
    } catch (error) {
      // 未接入隐私托管/未上架等场景查询失败，视为未同意
    }
    return false;
  }

  /**
   * 订阅隐私弹框签署结果公共事件：用户在标准化隐私弹窗点击同意后触发
   * （resultType 1 = 同意完整模式）。同意后执行涉及账号/云服务的业务。
   */
  private subscribePrivacyConsentEvent(): void {
    const subscribeInfo: commonEventManager.CommonEventSubscribeInfo = {
      events: ['usual.event.PRIVACY_STATE_CHANGED'],
    };
    commonEventManager.createSubscriber(subscribeInfo)
      .then((subscriber: commonEventManager.CommonEventSubscriber) => {
        this.privacySubscriber = subscriber;
        try {
          commonEventManager.subscribe(subscriber,
            (err: BusinessError, data: commonEventManager.CommonEventData) => {
              if (err) {
                return;
              }
              const raw = JSON.parse(data?.data ?? '{}') as PrivacyEventRaw;
              if (raw.resultType === 1 && !this.privacyConsented) {
                this.privacyConsented = true;
                this.unsubscribePrivacyConsentEvent();
                // 【会员收费已屏蔽】不恢复会员
                if (!MEMBERSHIP_DISABLED) {
                  this.restoreMemberFromIap();
                }
              }
            });
        } catch (error) {
          // 订阅失败时忽略：下次启动经查询签署状态补齐
        }
      })
      .catch(() => {
        // 创建订阅者失败时忽略
      });
  }

  /** 退订隐私弹框签署结果公共事件 */
  private unsubscribePrivacyConsentEvent(): void {
    if (this.privacySubscriber) {
      try {
        commonEventManager.unsubscribe(this.privacySubscriber);
      } catch (error) {
        // 退订失败时忽略
      }
      this.privacySubscriber = undefined;
    }
  }

  aboutToAppear(): void {
    // 首次渲染前初始化原生宿主（存档目录）
    retrohost.init(getContext(this).filesDir);
    // 沉浸式全屏布局：获取状态栏/底部手势条避让高度（内容 padding 避让，
    // 页面背景与弹窗遮罩延伸覆盖系统栏区域，颜色不割裂）
    getSafeAreaInsets(getContext(this)).then((insets: SafeAreaInsets) => {
      this.safeTop = insets.top;
      this.safeBottom = insets.bottom;
    });
    // 加载游戏页布局偏好（列表/网格；标题栏菜单切换）
    this.gameDisplayMode = loadAppSettings(getContext(this).filesDir).gameDisplayMode;
    // 加载自定义显示名（详情页重命名的游戏显示名，扫描列表时 displayNameOf 读取）
    loadCustomDisplayNames(getContext(this).filesDir);
    // 加载 ROM 备注名（详情页重命名的展示备注，不改动 ROM 文件本身）
    loadCustomRomAliases(getContext(this).filesDir);
    // 详情页返回（POP）时刷新列表与收藏（详情页内可能已重命名/删除/收藏）
    this.navPathStack.setInterception({
      didShow: (from: NavDestinationContext | NavBar, to: NavDestinationContext | NavBar,
        operation: NavigationOperation, isAnimated: boolean) => {
        if (operation === NavigationOperation.POP) {
          this.requestRomRefresh();
          this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);
          // 子页（如主题设置）可能已切换深浅色模式，返回时按当前页签刷新状态栏样式
          this.applyTabBarStyle();
        }
      },
    });
    this.refreshRomList();
    this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);
    // 读取本地会员标记，并异步从华为账号已购记录恢复（重装/换机找回）；
    // 隐私声明未同意（应用市场标准化隐私弹窗签署状态）前不执行涉及账号/云服务的业务，
    // 通过查询签署状态 + 监听隐私弹框签署结果公共事件，同意后再恢复
    this.isMember = loadLocalMembership(getContext(this).filesDir);
    this.privacyConsented = this.queryPrivacyConsented();
    if (this.privacyConsented) {
      // 【会员收费已屏蔽】不从账号已购记录恢复会员
      if (!MEMBERSHIP_DISABLED) {
        this.restoreMemberFromIap();
      }
    } else {
      this.subscribePrivacyConsentEvent();
    }
  }

  aboutToDisappear(): void {
    this.unsubscribePrivacyConsentEvent();
  }

  onPageShow(): void {
    // 从 Game 页返回后刷新列表（沙箱内文件可能被外部工具修改）
    this.requestRomRefresh();
    this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);
    // Game 页全屏退出会恢复系统栏，按当前页签刷新状态栏样式保持与页面背景一致
    this.applyTabBarStyle();
  }

  build() {
    Stack() {
      // HdsNavigation 作为页面根容器（faqs-arkui-1148）：
      //   标题栏（MINI）：GRADIENT_BLUR 滚动渐变模糊 + ADAPTIVE 自适应材质，
      //     关闭安全区避让（avoidLayoutSafeArea/enableComponentSafeArea）并配合
      //     ignoreLayoutSafeArea 让内容与模糊层延伸覆盖状态栏区域（一体沉浸）；
      //   底部导航：HdsTabs barFloatingStyle 悬浮磨砂胶囊页签栏
      //     （内容延伸到悬浮栏之下，各页签内容自行 bottomInset 避让）
      HdsNavigation(this.navPathStack) {
        HdsTabs({ controller: this.tabsController }) {
          // ---------- 页签 1：游戏（ROM 库） ----------
          TabContent() {
            GameTab({
              romList: this.romList,
              favoriteNames: this.favoriteNames,
              displayMode: this.gameDisplayMode,
              topInset: this.safeTop + 56,
              bottomInset: this.safeBottom + 64,
              scrollers: this.gameScrollers,
              onOpenRom: (rom: RomEntry) => {
                this.openRom(rom);
              },
              onToggleFavorite: (rom: RomEntry) => {
                this.toggleFavorite(rom);
              },
              onDeleteRom: (rom: RomEntry) => {
                this.confirmDeleteRom(rom);
              },
              onDeleteRoms: (roms: RomEntry[]) => {
                this.deleteRoms(roms);
              },
            })
          }
          .tabBar(this.tabsBar[0])

          // ---------- 页签 2：收藏 ----------
          TabContent() {
            FavoritesTab({
              romList: this.romList,
              favoriteNames: this.favoriteNames,
              scroller: this.favScroller,
              topInset: this.safeTop + 56,
              bottomInset: this.safeBottom + 64,
              onOpenRom: (rom: RomEntry) => {
                this.openRom(rom);
              },
              onToggleFavorite: (rom: RomEntry) => {
                this.toggleFavorite(rom);
              },
              onDeleteRom: (rom: RomEntry) => {
                this.confirmDeleteRom(rom);
              },
            })
          }
          .tabBar(this.tabsBar[1])

          // ---------- 页签 3：我的 ----------
          TabContent() {
            MineTab({
              romList: this.romList,
              isMember: this.isMember,
              navPathStack: this.navPathStack,
              scroller: this.mineScroller,
              topInset: this.safeTop + 56,
              bottomInset: this.safeBottom + 64,
            })
          }
          .tabBar(this.tabsBar[2])
        }
        .width('100%')
        .height('100%')
        .scrollable(false) // 关闭整页滑动切换，避免与游戏分类页签的左右滑动冲突
        .barOverlap(true) // 内容延伸到悬浮页签栏之下（沉浸布局）
        .vertical(false)
        .barPosition(BarPosition.End)
        .onChange((index: number) => {
          this.currentTabIndex = index;
          this.applyTabBarStyle();
        })
        // 底部悬浮磨砂胶囊页签栏（参考 Spatialization 官方示例）：
        //   barBottomMargin 避让底部手势条；ADAPTIVE 自适应材质悬浮磨砂
        .barFloatingStyle({
          barBottomMargin: this.safeBottom > 0 ? this.safeBottom : $r('sys.float.padding_level8'),
          adaptToHandedness: true,
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.ADAPTIVE,
            materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
          },
        })
      }
      .titleMode(HdsNavigationTitleMode.MINI)
      .hideBackButton(true)
      .mode(NavigationMode.Stack)
      // HDS 标题栏（UI Design Kit）：标题随页签切换，游戏页带「切换布局/导入」菜单；
      // GRADIENT_BLUR 滚动渐变模糊 + ADAPTIVE 系统自适应材质，
      // 关闭安全区避让（avoidLayoutSafeArea/enableComponentSafeArea）并配合
      // ignoreLayoutSafeArea 让内容与模糊层延伸覆盖状态栏区域（一体沉浸）。
      .titleBar({
        content: {
          title: { mainTitle: this.currentTitle() },
          menu: this.buildMenus(),
        },
        style: {
          scrollEffectOpts: {
            enableScrollEffect: true,
            scrollEffectType: HdsScrollEffectType.GRADIENT_BLUR,
          },
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.ADAPTIVE,
            materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
          },
        },
        avoidLayoutSafeArea: false,
        enableComponentSafeArea: false,
      })
      // 绑定各页签滚动容器：滚动时标题栏渐变模糊浮现（bindToScrollable 驱动）
      .bindToScrollable(this.gameScrollers.concat([this.favScroller, this.mineScroller]))
      // 内容延伸进系统安全区：标题栏模糊层/页签内容直达屏幕顶端与底部
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      // 从子页面（设置等 NavDestination）返回主页时恢复当前页签对应的状态栏样式
      // （子页面 onShown 会设置不透明状态栏，「我的」页渐变需白图标需在返回后重设）
      .onNavBarStateChange((isVisible: boolean) => {
        if (isVisible) {
          this.applyTabBarStyle();
        }
      })
      .bindSheet(this.showMemberSheet!!, this.memberSheetBuilder(), {
        detents: [SheetSize.MEDIUM, SheetSize.LARGE],
        dragBar: true,
        showClose: true,
        backgroundColor: $r('app.color.page_background'),
        onWillDisappear: () => {
          this.showMemberSheet = false;
        },
      })

      // 批量导入进度弹窗已改为 promptAction.openCustomDialog（见 openImportProgressDialog）：
      // 模态遮罩防误操作，禁止点击外部/返回键关闭，仅「取消」按钮可退出
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
