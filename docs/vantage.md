# Vantage 与 NovaXWRT 界面

[概览](../evidence/release/home-desktop.png) · [手机向导](../evidence/release/setup-phone.png) · [手机风扇控制](../evidence/release/fan-phone.png) · [终端和无线](novax-devices.md)

发布版使用 [Vantage 1.4.1](https://github.com/anothaDev/luci-theme-vantage/tree/ddccdf3108eebf44edc9e320734b8a24f5a98160)。通用主题的修改由 [Git 邮件补丁](../upstream/vantage.mbox) 在锁定基线上重放，`scripts/vantage-source.sh` 检查最终提交是否为 `29def4de3eaf6c0f54e3468810ec2ff993d4b5d3`。两平台都选用了主题、仪表盘和中文包。[装配补丁](../patches/14-luci-vantage.patch) 负责固件中的主题选择、状态页和菜单。

自研页面使用 `novax.js` 和 `novax.css`，组件在 `.nx-app` 范围内继承通用主题变量。移动端开关行采用弹性布局，标签与开关独立占位。成品 LuCI 的实测范围见[验证记录](validation.md)。

## 设计取舍

| 区域与上游原文件 | 已删减 | 保留内容 |
| --- | --- | --- |
| `themes/vantage/sysauth.ut`、`vantage/login.js`、主题设置和翻译 | 删除背景网格、粒子画布、独立脚本、对应开关与文案，去掉卡片阴影 | 主机名、登录表单、错误、密码操作、主题偏好与会话清理 |
| `themes/vantage/header.ut`、`resources/menu-vantage.js` | 移除装饰脉冲、选中条、搜索边线和分隔线 | 实际状态、操作、动态菜单、固定栏、搜索、选中实色面 |
| `vantage/app.css`、`kit.js`、`chart.js`、`layout.js`、`grid.js` | 去掉重复标记、无线面板顶线、卡片描边、渐变图层与纯装饰指示 | 新建或重置宽屏布局优先放吞吐、无线与系统信息，拓扑下移，保留已有布局。图表刻度、拓扑连线和图标表达数据或动作。自定义背景默认关闭 |
| `vantage/vantage.css`、`vantage/app.css` | 表格、输入、选择器、按钮、对话框、校验、焦点和加载改为无描边、无细环、无渐变的实色面 | 聚焦与选中使用不同底色，错误保留文本，错误聚焦加强底色对比。保留系统高对比与减少动效分支 |

## 共用尺度与组件

主题公开变量在 `luci-theme-vantage/htdocs/luci-static/vantage/vantage.css` 声明。字号与长度使用 rem，表内像素值以浏览器默认 16 px 根字号为例。自研应用从 `packages/luci-app-onboarding/htdocs/luci-static/resources/novax.css` 的 `.nx-app` 继承，其他主题使用明暗色回退值。避免自行重设局部控件高度或焦点环。

| 用途 | 变量与用法 |
| --- | --- |
| 表面和信息层级 | `--v-bg`、`--v-surface`、`--v-surface-2/3/4` 用于背景、内容、分组、输入及悬停。`--v-text`、`--v-text-2/3` 用于正文与辅助信息 |
| 操作与反馈 | 主操作成对使用 `--v-accent-fill`、`--v-accent-fill-ink`，选中用 `--v-accent-soft` 与 `--v-accent-text`，键盘用 `--v-key` 与 `--v-key-ink`。状态使用 `--v-ok/warn/err/info` 对应的 `-text` 和 `-soft`，配合文字和语义属性 |
| 字体 | `--v-title` 26–34，`--v-subtitle` 18，`--v-fs-md` 14。`--v-fw-regular/medium/semibold/bold` 依次 400、500、600、700。`--v-body-leading` 1.5、`--v-heading-leading` 1.25 |
| 控件 | `--v-ctl-h` 桌面 40、触屏至少 44。`--v-field-size` 桌面 14、触屏 16，`--v-field-px` 13，`--v-field-leading` 取 1.25rem 与 1.25em 较大者。`--v-control-size` 14、`--v-ctl-px` 16、`--v-control-leading` 1.3，`--v-icon` 20 |
| 空间与形状 | `--v-sp-0-5/1/1-5/2/3/4/5/6/8` 依次 2、4、6、8、12、16、20、24、32。分区复用 `--v-card-px/py`。`--v-r-sm`、`--v-r`、`--v-r-lg`、`--v-r-xl` 分别 7、12、20、28，`--v-pill` 用于动作 |
| 动效 | `--v-duration` 180 ms 与 `--v-enter`。仅对被操作对象做单次过渡，尊重 `prefers-reduced-motion` |

在自研 LuCI 视图中导入 `'require novax as nx';`，使用 `nx.page` 返回 Promise，已有根节点可等待 `nx.ready`。保持 `.cbi-*`、`.btn`、`.table`、`label[for]`、`aria-expanded` 和 LuCI 校验语义。跨包使用时保证安装提供 `novax.js` 的包。示例为现有视图的呈现层，不含 RPC。

```js
const mode = nx.select('mode', choices, current);
return nx.page('settings', [
    nx.title(_('Settings')),
    nx.section(_('Network'), [nx.line(_('Mode'), mode)]),
    E('div', { 'class': 'nx-actions' }, [nx.button(_('Save'), save, true)])
]);
```

## 本地复现

使用 Git、Bash、Node 24、Python 3.9+、Playwright 与 Chrome。首次准备仅下载锁定的公开源码。预览只监听回环地址，模拟状态按页面重置，请单人顺序访问。不要填写真实账户、密码或订阅。下列三个启动命令在独立终端任选其一运行，沿用同一 `src`。自动化检查另起临时端口。

```sh
src=$(mktemp -d)
out=$(mktemp -d)
tests/vantage/prepare.sh "$src"
git -C "$src/patched" log -5 --oneline
node tests/vantage/preview.js "$src" --stock
node tests/vantage/preview.js "$src"
PORT=18740 node tests/vantage/preview.js "$src" --stock --before

python3 tests/vantage/check.py "$src" "$out"
```

- `$src/patched` 是可单独审阅的原项目 Git 仓库，可直接运行 `git -C "$src/patched" diff ddccdf3 HEAD`。`$src/assembled` 另存固件装配副本。可选 `--part devices` 仅回放控制与策略场景。测试支持 `--channel bundled` 使用已装的 Playwright Chromium，历史对照脚本需要额外的旧版源码，当前版本的预览与测试无需运行它。
- [原生 LuCI](http://127.0.0.1:18741/interfaces) 使用 OpenWrt LuCI `796b9c6` 的登录、菜单与视图，无自研软件包。打开 `/login?error`、`/dashboard`、`/interfaces`、`/wireless`、`/dhcp`、`/system`。试 Tab 聚焦、侧栏固定、搜索、切换外观、编辑接口及租约，原版对照为 18740 端口。
- [固件预览](http://127.0.0.1:18742/) 使用锁定的 ImmortalWrt LuCI `5dac2a41`。首页可切 `/?noPassword&recovery`。进入 `/setup` 展开兼容选项，切换 PPPoE，试空值校验，使用任意合成输入演练应用与重连。`/setup?done&offline#subscription` 和 `/setup?done&fail#subscription` 分别模拟离线与导入失败，`/setup?done&x86` 模拟无无线设备。
- `/dns` 试域名校验、解析与保存，`/overrides`、`/forwards`、`/whitelist` 验证长地址和列表。`/fan` 切手动、展开高级、调速、保存，`/fan?safety` 查看保护状态。`/mosdns` 切到高级页，`/passwall` 在手机展开行操作。


在上述预览环境中运行 `python3 tests/vantage/check.py "$src" "$out" --part toggles`，检查风扇、旧设备网络和 DNS 开关与文字是否重叠，并测试点击与复位。

开发阶段的[主题对照图集](../evidence/vantage/index.html)使用模拟内容，保留了原始主题、早期布局和界面演进。运行 `python3 tests/vantage/portable.py review.html` 可打包这份离线对照资料。发布版请以 [release 截图](../evidence/release/) 为准。
