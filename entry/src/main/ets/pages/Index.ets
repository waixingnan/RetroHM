/*
 * pages/Index.ets —— 主界面宿主页
 * 职责：
 *   1. 持有共享状态（ROM 列表、收藏名单）并负责扫描、导入、删除、收藏等数据操作；
 *   2. 底部导航栏：游戏（ROM 库）/ 收藏 / 我的 三个页签，页面实现分别在
 *      pages/tab/GameTab.ets、pages/tab/FavoritesTab.ets、pages/tab/MineTab.ets；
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
import { RomEntry, FORMATS_HINT, isSupportedRom, scanRomEntries } from '../common/RomLibraryUtil';
import { deleteRomWithSaves, extensionOf } from '../common/GameUtil';
import { loadFavoriteNames, saveFavoriteNames, isFavorite } from '../common/FavoriteUtil';
import {
  FREE_IMPORT_LIMIT,
  isDevUnlocked,
  loadLocalMembership,
  restoreMembership,
  saveLocalMembership,
} from '../common/MemberUtil';
import { GameTab } from './tab/GameTab';
import { FavoritesTab } from './tab/FavoritesTab';
import { MineTab } from './tab/MineTab';
import { GameDetailParam } from './GameDetail';
import { MemberSheet } from './component/MemberSheet';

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
  // 收藏的 ROM 文件名列表（与 romList 联动过滤展示）
  @Local favoriteNames: string[] = [];
  // 底部导航当前页索引（0 游戏 / 1 收藏 / 2 设置）
  @Local currentTabIndex: number = 0;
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
  // 内容区 Tabs 控制器（底部导航由 Navigation 工具栏承担，Tabs 仅做页面切换）
  private tabsController: TabsController = new TabsController();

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

  /** 收藏/取消收藏（立即持久化并提示） */
  private toggleFavorite(rom: RomEntry): void {
    if (isFavorite(this.favoriteNames, rom.name)) {
      this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== rom.name);
      this.getUIContext().getPromptAction().showToast({ message: '已取消收藏' });
    } else {
      this.favoriteNames = this.favoriteNames.concat([rom.name]);
      this.getUIContext().getPromptAction().showToast({ message: '已收藏' });
    }
    saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
  }

  /** 把用户文件 URI 拷贝进沙箱 roms 目录 */
  private copyRomIntoSandbox(uri: string, fileName: string): boolean {
    const destPath = `${this.romsDir()}/${fileName}`;
    // 打开源（URI）与目标（沙箱路径），fd 级拷贝
    const srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    const destFile = fs.openSync(destPath,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.copyFileSync(srcFile.fd, destFile.fd);
      return true;
    } finally {
      fs.closeSync(srcFile);
      fs.closeSync(destFile);
    }
  }

  /** 弹窗提示不支持的文件（含支持格式说明） */
  private showUnsupportedDialog(unsupported: string[], zipFailed: string[]): void {
    // 文件过多时只展示前 5 个，避免弹窗过长
    const brief = (names: string[]): string => names.length > 5
      ? `${names.slice(0, 5).join('、')} 等 ${names.length} 个文件`
      : names.join('、');
    let message = '';
    if (unsupported.length > 0) {
      message += `无法导入：${brief(unsupported)}\n\n`;
    }
    if (zipFailed.length > 0) {
      message += `无法提取：${brief(zipFailed)}\n（损坏、非 zip 格式或内无可用 ROM）\n\n`;
    }
    message += `支持的格式：\n${FORMATS_HINT}`;
    this.getUIContext().showAlertDialog({
      title: '不支持的文件格式',
      message: message,
      confirm: {
        value: '知道了',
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
    // 清理上次残留的临时目录
    if (fs.accessSync(workDir)) {
      fs.rmdirSync(workDir);
    }
    fs.mkdirSync(workDir, true);
    try {
      // 1. 压缩包拷入沙箱（zlib 仅支持沙箱路径）
      const zipPath = `${workDir}/archive.zip`;
      const srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const zipFile = fs.openSync(zipPath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.copyFileSync(srcFile.fd, zipFile.fd);
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(zipFile);
      }
      // 2. 解压到临时目录（保留内部子目录结构）
      // 注意：zlib.decompressFile 要求目标目录必须预先存在（否则报 900002）
      const extractDir = `${workDir}/extracted`;
      fs.mkdirSync(extractDir, true);
      await zlib.decompressFile(zipPath, extractDir);
      // 3. 递归遍历解压产物（recursion 返回以 / 开头的文件相对路径），导入受支持的 ROM
      const entries: string[] = fs.listFileSync(extractDir, { recursion: true });
      let imported = 0;
      for (const entry of entries) {
        if (imported >= maxCount) {
          break; // 达到本次导入上限（免费版剩余名额）
        }
        const baseName = entry.split('/').pop() ?? '';
        if (!isSupportedRom(baseName)) {
          continue;
        }
        if (this.copyRomIntoSandbox(`${extractDir}${entry}`, baseName)) {
          imported++;
        }
      }
      return imported;
    } finally {
      // 4. 无论成败清理临时目录
      if (fs.accessSync(workDir)) {
        fs.rmdirSync(workDir);
      }
    }
  }

  /** 会员导入限制是否生效（终身会员或 24 小时开发者临时解锁期内不限制） */
  private memberLimited(): boolean {
    return !this.isMember && !isDevUnlocked(getContext(this).filesDir);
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
      for (const uri of uris) {
        // 从 URI 提取原始文件名（中文文件名需反解码）
        const rawName = uri.split('/').pop() ?? 'rom.bin';
        const fileName = decodeURIComponent(rawName);
        const ext = extensionOf(fileName);
        if (ext === 'zip') {
          // zip 压缩包：解压提取其中的 ROM
          if (quota <= 0) {
            limitReached.push(fileName); // 免费名额已用完
            continue;
          }
          try {
            const extracted = await this.extractZipAndImport(uri, quota);
            if (extracted > 0) {
              imported += extracted;
              quota -= extracted;
            } else {
              zipFailed.push(fileName); // 解压成功但内无可用 ROM
            }
          } catch (error) {
            const err = error as BusinessError;
            console.error(`[RetroHM] extract zip ${fileName} failed: ${err.code} ${err.message}`);
            zipFailed.push(fileName); // 损坏或非 zip 格式
          }
          continue;
        }
        if (!isSupportedRom(fileName)) {
          unsupported.push(fileName);
          continue;
        }
        if (quota <= 0) {
          limitReached.push(fileName); // 免费名额已用完
          continue;
        }
        // 同名覆盖已有 ROM 时不占用新名额
        const overwrite = fs.accessSync(`${this.romsDir()}/${fileName}`);
        if (this.copyRomIntoSandbox(uri, fileName)) {
          imported++;
          if (!overwrite) {
            quota--;
          }
        }
      }
      if (imported > 0) {
        this.getUIContext().getPromptAction().showToast({ message: `已导入 ${imported} 个 ROM` });
      }
      if (limitReached.length > 0) {
        // 免费名额用尽：说明未导入的文件并引导升级会员
        this.getUIContext().showAlertDialog({
          title: '已达到免费版上限',
          message: `免费版最多导入 ${FREE_IMPORT_LIMIT} 个游戏，` +
            `本次其余 ${limitReached.length} 个文件未导入。\n\n` +
            `升级终身会员后不限数量导入。`,
          confirm: {
            value: '知道了',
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
      this.getUIContext().getPromptAction().showToast({ message: `导入失败：${err.message}` });
    } finally {
      this.importing = false;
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
    this.getUIContext().getPromptAction().showToast({ message: `已删除 ${deleted} 个游戏` });
  }

  /** 删除游戏（二次确认）：ROM 文件、电池存档、即时存档、设置一并删除 */
  private confirmDeleteRom(rom: RomEntry): void {
    this.getUIContext().showAlertDialog({
      title: '删除游戏',
      message: `确定删除「${rom.name}」吗？\n游戏文件、存档与设置将一并删除，不可恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: Color.Red,
        action: () => {
          try {
            deleteRomWithSaves(getContext(this).filesDir, rom.path, rom.name);
            // 同步移除收藏记录
            this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== rom.name);
            saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
            this.getUIContext().getPromptAction().showToast({ message: '已删除' });
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: `删除失败：${err.message}` });
          }
          this.refreshRomList();
        },
      },
    });
  }

  /** 底部导航工具栏（CustomBuilder 自定义写法）：平板/横屏 Stack 模式下不会收进右上角，固定显示在底部 */
  @Builder
  private bottomToolbar() {
    Row() {
      this.toolbarItem(0, $r('sys.symbol.gamecontroller'), '游戏')
      this.toolbarItem(1, $r('sys.symbol.star'), '收藏')
      this.toolbarItem(2, $r('sys.symbol.person'), '我的')
    }
    .width('100%')
    .height('100%')
    .border({ width: { top: 1 }, color: $r('app.color.divider_color') })
  }

  /** 工具栏单项：符号图标 + 文字，选中高亮（CustomBuilder 无 ACTIVE 内置切换逻辑，高亮由三目直出） */
  @Builder
  private toolbarItem(index: number, icon: Resource, label: string) {
    Column({ space: 3 }) {
      SymbolGlyph(icon)
        .fontSize(22)
        .fontColor([this.currentTabIndex === index
          ? $r('app.color.accent_primary') : $r('app.color.text_secondary')])
      Text(label)
        .fontSize(11)
        .fontColor(this.currentTabIndex === index
          ? $r('app.color.accent_primary') : $r('app.color.text_secondary'))
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.currentTabIndex = index;
      this.tabsController.changeIndex(index);
    })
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
                this.restoreMemberFromIap();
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
    // 详情页返回（POP）时刷新列表与收藏（详情页内可能已重命名/删除/收藏）
    this.navPathStack.setInterception({
      didShow: (from: NavDestinationContext | NavBar, to: NavDestinationContext | NavBar,
        operation: NavigationOperation, isAnimated: boolean) => {
        if (operation === NavigationOperation.POP) {
          this.refreshRomList();
          this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);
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
      this.restoreMemberFromIap();
    } else {
      this.subscribePrivacyConsentEvent();
    }
  }

  aboutToDisappear(): void {
    this.unsubscribePrivacyConsentEvent();
  }

  onPageShow(): void {
    // 从 Game 页返回后刷新列表（沙箱内文件可能被外部工具修改）
    this.refreshRomList();
    this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);
  }

  build() {
    // Navigation 作为页面根容器（faqs-arkui-1148）；
    // 底部导航为 Navigation 工具栏 toolbarConfiguration 的 CustomBuilder 自定义写法：
    // 相比 Array<ToolbarItem> 写法，CustomBuilder 在平板/横屏 Stack 模式下不会收进右上角，固定显示在底部
    Navigation(this.navPathStack) {
      Tabs({ barPosition: BarPosition.End, controller: this.tabsController }) {
        // ---------- 页签 1：游戏（ROM 库） ----------
        TabContent() {
          GameTab({
            romList: this.romList,
            favoriteNames: this.favoriteNames,
            importing: this.importing,
            onImport: () => {
              this.importRomByFile();
            },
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

        // ---------- 页签 2：收藏 ----------
        TabContent() {
          FavoritesTab({
            romList: this.romList,
            favoriteNames: this.favoriteNames,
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

        // ---------- 页签 3：我的 ----------
        TabContent() {
          MineTab({
            romList: this.romList,
            isMember: this.isMember,
            navPathStack: this.navPathStack,
          })
        }
      }
      .width('100%')
      .height('100%')
      .barHeight(0) // 隐藏 Tabs 自带页签栏，底部导航由 Navigation 工具栏承担
      .scrollable(false) // 关闭整页滑动切换，避免与游戏分类页签的左右滑动冲突
      .onChange((index: number) => {
        this.currentTabIndex = index;
      })
    }
    .hideBackButton(true)
    .mode(NavigationMode.Stack)
    .toolbarConfiguration(this.bottomToolbar(), {
      backgroundColor: $r('app.color.page_background'),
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
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
