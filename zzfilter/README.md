# ZZFilter —— 转转筛选助手（iOS 越狱插件 / .deb）

给转转 App 的商品列表页加一个悬浮「筛选」入口：
按 **型号 / 系统版本 / 价格区间 / 内存大小 / 系统版本上限** 过滤当前列表商品，
点击结果直接跳转该手机的详情页。

> ⚠️ 仅用于个人学习研究。注入第三方 App 违反其用户协议，存在封号风险；
> 请勿用于批量抓取数据、黄牛抢购等用途。使用即表示自行承担后果。

---

## 零、最简单路线：GitHub Actions 自动编译（推荐）

不用装 WSL，不用管理员，不用配置编译环境。

1. 打开 https://github.com/new，建一个空仓库，名字任意（比如 `zzfilter`）
2. 把本文件夹里的所有内容上传到该仓库根目录（可以直接网页拖拽，或用 Git 推送）
3. 进入仓库 → **Actions** → 找到 `Build ZZFilter deb` → 点 **Run workflow**
4. 等大概 5 分钟后完成，点进该 workflow → 下载 `zzfilter-deb` 这个 artifact
5. 解压 artifact，得到 `.deb`，用 爱思助手/Filza 安装到手机

> 注意：GitHub Actions 用 macOS 云端环境编译，所有工具链自动下载，编译产物是 **rootless** 版（适配 Dopamine）。

---

## 一、工作原理（为什么不抓包也能用）

不依赖转转内部类名的通用方案：

1. 注入后向 `keyWindow` 添加可拖动悬浮球「筛」；
2. 面板里选好条件后点「开始筛选」，插件扫描当前列表页
   （`UITableView` / `UICollectionView`）可见商品卡片上的文字，
   用正则解析出 **价格、型号、内存、系统版本** 并过滤；
3. 点击结果行时，调用转转自己列表的 `didSelect` 代理方法 ——
   等于替你「点了一下」那个商品，转转按它自己的逻辑打开详情页；
4. **长按悬浮球 = 探针**：dump 当前页面 VC / 视图结构到
   `/var/mobile/zzfilter_dump.txt`，供你后续做深度 hook 时参考。

限制：只能筛出列表卡片文字里**看得见**的信息。验机报告里的电池效率、
保修等深度数据在 App 的数据模型里，需要逆向后把 `ZZParseCell()` 换成
直接读模型字段（见「五、深度接入」）。

---

## 二、环境要求

| 项目 | 要求 |
|---|---|
| 手机 | 已越狱 iPhone（iOS 13+，palera1n / Dopamine / unc0ver 均可） |
| 构建机 | macOS，或 Windows 10/11 的 **WSL2 Ubuntu** |
| 工具链 | [Theos](https://github.com/theos/theos) + iOS SDK + clang |

Windows（你当前环境）安装 Theos 的精简步骤：

```bash
# 在 WSL2 Ubuntu 里：
sudo apt update && sudo apt install -y git curl build-essential clang perl
curl -fsSL https://raw.githubusercontent.com/theos/theos/master/install.sh | bash
# 按提示装好 $THEOS 后，还需要一个 iOS SDK：
#   https://github.com/theos/sdks 下载 iPhoneOS16.x.sdk 放到 $THEOS/sdks/
```

## 三、构建 .deb

```bash
cd zzfilter            # 本目录（WSL 里可通过 /mnt/c/Users/16175/Desktop/... 访问）
make package           # 输出 packages/*.deb

# 无根越狱（Dopamine / palera1n rootless）改用：
THEOS_PACKAGE_SCHEME=rootless make package
```

## 四、安装与使用

1. 把 `.deb` 传到手机（爱思助手 / Filza / `scp`），用 Filza 点击安装，
   或 ssh 到手机执行：
   ```bash
   dpkg -i com.zzfilter.tweak_0.1.0_iphoneos-arm.deb
   killall -9 ZhuanZhuan   # 进程名以 ps aux 查到的为准
   ```
2. 打开转转，搜索「手机」进入**商品列表页**，屏幕右侧会出现蓝色悬浮球「筛」；
3. 点开悬浮球 → 选型号/系统/内存/价格 →「开始筛选」；
4. 列表加载下一页后想扩大范围，点「加载更多」再重新筛选；
5. **点结果行** → 面板关闭，转转自动跳进那个手机的详情页；
6. 悬浮球可以拖动；**长按**触发探针 dump。

## 五、深度接入（可选）

通用解析基于卡片文字，够用但不够准。想拿到完整商品数据：

1. 长按悬浮球，看 dump 出的 VC 类名；
2. 在手机上装 [FLEX](https://github.com/FLEXTool/FLEX)（越狱源里有），
   或电脑上用 `frida-trace -U 转转` 观察点击商品时调用的方法；
3. 找到转转的「商品模型类」后，在 `Tweak.xm` 里 `%hook` 对应的数据源方法，
   把 `ZZParseCell()` 替换成直接读模型属性（商品 ID、价格、验机报告等）；
4. 拿到商品 ID 后也可以直接 push 它的详情 VC 或调用它的 Router，
   替代现在的「模拟点击」方案。

## 六、需要按实际情况修改的地方

| 文件 | 位置 | 说明 |
|---|---|---|
| `ZZFilter.plist` | `Bundles` | 转转的 Bundle ID，已确认填好：`com.wuba.zhuanzhuan`（转转大改版若换包名需同步更新） |
| `control` | Architecture | 无根越狱打包时 Theos 会自动处理；手动装不上可改成 `iphoneos-arm64` |
| `Tweak.xm` | 选项数组 | 型号/系统/内存列表可自行增删 |

## 七、常见问题

- **装了没反应**：90% 是 Bundle ID 不对 → 改 `ZZFilter.plist` 重新打包；
  少数是注入库没装（rootless 需要 `ellekit`，有根需要 `mobilesubstrate`）。
- **筛选结果为空**：先确认停在商品列表页、列表里有商品；卡片文字里没有
  「iPhone xx / ¥xxxx」格式的信息时解析不到，属正常限制。
- **转转更新后闪退**：App 大版本改版可能导致 hook 冲突，先卸载插件
  （`dpkg -r com.zzfilter.tweak`）再排查。
