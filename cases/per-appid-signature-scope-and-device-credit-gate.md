# 同一 mtop 网关多 appId：签名校验范围差异与设备信用门

> 难度：★★★★☆
> 还原方案：B: 沙箱执行（vm 直接跑原始 SDK）+ E: jsdom 环境模拟
> 实现语言：Node.js
> 最后验证日期：2026-12-09
> 平台类型：通用（已脱敏）
> 适用范围：`h5api.m.taobao.com/h5/mtop.relationrecommend.wirelessrecommend.recommend/2.0/`，appId `34385`（商品流）/ `44720`（联想词）；`fireyejs 1.234.37`、`et_f.js 1.84.16`、`um.js 1.93.0`、`collina.js 1.140.0`、`baxiaCommon 2.5.38`、`mtop 2.7.3`；新播种 cna（曾绑账号、测试时已退出登录）；Camoufox MCP 1.13.1
> 到达层级：S2（离线签名被服务端接受）+ S3（命中商品数据）+ S4 部分（多页连续、跨 IP）
> 失效条件：`fireyejs` 升版（`ver` 变化）、baxia 改注入策略、`cna` 信用体系调整、appId 校验策略收紧

本案例的结论只对上述范围成立，不是全局规则。

---

## 一句话结论

**同一个 api 名、同一套 SDK、同一条 cookie，不同 `appId` 的校验强度可以完全不同**：`appId=34385` 的 `bx-ua` 既不校验存在也不校验内容（`fast-load` 字面量、随机值、完全不传都能过），真正的门是设备信用 `cna`；`appId=44720` 则真校验签名，`fast-load` 直接 `FAIL_SYS_ILLEGAL_ACCESS`。**先按 appId 分别做消融，再决定要不要还原算法**，这一步能省掉整个逆向工程。

---

## 技术指纹

### JS 特征

- [x] 网关统一走 `mtop` 协议，query 固定包含 `jsv/appKey/t/sign/api/v/type/data`；`appKey=12574478`、`jsv=2.7.4`
- [x] 安全参数由 **baxia 的 XHR 拦截器**注入，不在业务代码、也不在 `mtop.js` 里：`sd/baxia/2.5.38/baxiaCommon.js` 定义 `NC_PARAM_UA="bx-ua"`、`NC_PARAM_UMIDTOKEN="bx-umidtoken"`、`NC_PARAM_ET="bx_et"`、`NC_PARAM_PIP="x-pipu2"`
- [x] 取值入口集中在 `window.__baxia__.getFYModule` / `postFYModule` / `etModule` 三个对象上
- [x] 生产 `bx-ua` 的是 `AWSC/fireyejs/1.234.37/fireyejs.js`（单行 542299 B，JSVMP），**不是** `AWSC/WebUMID/1.93.0/um.js`
- [x] 设备落地上报：`umdcv4.taobao.com/repWd.json?e=2072&sv=247&pv=234&pn=...&bx-ua=234!...&bx-umidtoken=T2gA...`

### 参数特征

- [x] `bx-ua`：前缀 `234!` + Base64（含 `+` `/` `=`）。浏览器实测 1656~1684 字符，本地离线 1256~1300 字符。**一次性，成功用过即废**
- [x] `bx-umidtoken`：`T2gA` 开头，实测 68 字符，末尾 `=`
- [x] `bx_et`：`h` 开头 + Base64url（无填充），末尾用 `.` 代替 `=`；`pad = (3 - payloadBytes % 3) % 3`
- [x] `sign`：32 位小写 hex（MD5）
- [x] `cna`：24 字符（如 `HqafI8xyORECAX0+A5ty8kUg`），cookie 有效期实测 `expires_in ≈ 34558938s ≈ 400 天`；前端只读写不生成
- [x] `localStorage["__ETAG__CNA__ID__"]` = `YYYYMMDD_<urlencode(cna)>`，可作 cna 生成日期旁证

### 请求特征

- [x] 页面按 `awsc.js` → `AWSC.use("fy")` → `fireyejs` → `fireyejs.init(cfg)` 顺序装载
- [x] 2.0 接口偏好 `type=jsonp` / `dataType=jsonp`，响应是 `mtopjsonpN({...})` 包裹
- [x] 混淆 SDK 体积特征：`fireyejs` 542 KB、`et_f.js` 332 KB、`collina.js` 249 KB、`um.js` 178 KB
- [x] `et_f.js` 自带错误打点 `//acjs.<vendor>/error?v=et_h156`，**每报一次就精确指出缺哪项环境**

### 反调试特征

- [x] 未观察到 `debugger` 陷阱或 `Function.toString` 检测
- [x] 阻挡在服务端：`RGV587_ERROR::SM`（风控）、`FAIL_SYS_ILLEGAL_ACCESS::非法请求`（参数不被接受）、`FAIL_SYS_USER_VALIDATE`（设备不被信任）、`FAIL_SYS_TOKEN_EXOIRED`（令牌层）

### 混淆类型

- [x] JSVMP：`fireyejs`、`um.js`、`et_f.js` 均为单行状态机（`switch(31&Oa)` 一类），字符串 XOR 加密
- [x] `securitySDK.umd.js` 为 obfuscator.io 风格（`_0x` 前缀 + 字符串数组）

### 指纹检测规则（Agent 执行）

```
快速检测命令（30秒内完成）：
  - scripts(action='list', filter='<cdn>')  → 命中 fireyejs / collina / et_f / baxiaCommon / mtop 任一
  - search_code(keyword="bx-ua")             → 命中 baxiaCommon.js（定义处）
  - evaluate_js("typeof window.__baxia__.getFYModule") → object
  匹配判定：以上 3 项中命中 2 项以上 → 高置信度匹配
```

---

## 问题定位记录

```
现象：appId=34385 未登录时 HTTP 200 + ret=RGV587_ERROR::SM，伴随 302 → login.taobao.com
      appId=44720 未登录时 HTTP 200 + ret=FAIL_SYS_ILLEGAL_ACCESS
失败层：
      - 34385：会话/设备层。依据：换上曾绑账号的 cna 后（且已退出登录）同一请求 SUCCESS
      - 44720：动态值层。依据：同会话同 URL，换 bx-ua 值即翻转结果
路线：R0（34385 不生成签名）+ R3（44720 补环境跑原始 SDK）
外部依赖：cna 需一次浏览器播种；签名可完全离线
结论强度：
      证明 —— 34385 对 bx-ua 不校验存在也不校验内容（B/C 消融均 SUCCESS）
      证明 —— 44720 真校验 bx-ua（fast-load 必失败，真值必成功）
      支持 —— cna 是纯设备信用载体（随机化立即 FAIL_SYS_USER_VALIDATE）
```

---

## 加密方案

### 1. `sign`（可纯算法还原）

```
sign = md5(token + "&" + t + "&" + appKey + "&" + data)
```

- `token` = cookie `_m_h5_tk` 中 `_` 之前的部分
- `t` = 毫秒时间戳；`appKey = 12574478`
- `data` = 业务 JSON 字符串（**必须是最终发送用的那一份**，含二次转义的 `params`）
- 首次无 token → 服务端回 `FAIL_SYS_TOKEN_EMPTY` 并 `Set-Cookie: _m_h5_tk`，二次带 token 即可

### 2. `bx-ua` / `bx-umidtoken`（fireyejs JSVMP，R3 补环境）

调用面（浏览器主世界实测）：

```js
window.__baxia__.getFYModule.getFYToken("https://h5api.m.taobao.com/h5/.../2.0/?...")
// => "234!tvJeKbMteePWWfIv/A4T1vxItRRzqIvLlMR3NmmmXME/60/H1U7VGbOugJFrfu..."
window.__baxia__.getFYModule.getUidToken()
// => "T2gAFH_izG0XAJr7FZduiMCgly_AQg_gvS4oPmp2-OcxqcakFDUfuRYkYrNNxxzeIn8="
```

`fyObj`（= fireyejs exportObj）的内部分发：

| 成员 | 实现 | opcode |
|---|---|---|
| `getVersion()` | `return 234` | —— |
| `getFYToken(n)` | `i(l[6], null, 28, n)` | **28** |
| `getUidToken(n)` | `i(l[6], null, 47, n)` | **47** |
| `init(n, cb)` | `i(l[6], null, 34, n, cb)` | 34 |
| `UBInit` / `getUBHeader` / `resetSA` / `startRecord` | opcode 36 / 51 / 11 / 32 | |

包装层决定入参：`getFYToken(e)` 把 `e`（string 或 `{reqUrl}`）写进共享 config 的 `reqUrl` 再调 VM → **不同 reqUrl 产出不同载荷**。

**版本号判据（关键纠偏）**：`getVersion()=234` 对应 `234!` 前缀 → 生产者是 `fireyejs 1.234.37`；`um.js` 的 `getVersion()` 返回 `107.85`，其导出面只有 `{st, init, getVersion, at}`，**没有** `getFYToken`。旁证：设备上报 `pv=234&sv=247` 与 `fyObj.ver/jsv` 一致。

**唯一硬依赖**：`window.matchMedia("(display-mode: fullscreen)")`。关掉它直接 `a[8][Ae] is not a function`。其余（`navigator.storage`、`requestIdleCallback`、`performance.timing/navigation`、`navigator.connection`、canvas）关掉仍能出值。

**`bx-umidtoken` 不是算出来的**：fireye 只读 `localStorage["lswucn"]`；浏览器里删掉该键后 `getUidToken()` 立刻返回空串。生成者是 `um.js`，且跑在同源 iframe。离线方案 = 播种一次该缓存后注入。

### 3. `bx_et`（et_f.js，R3 补环境）

```js
window.etSign(url)                  // 与 __baxia__.etModule.getETToken 同为 VM opcode 12，只差第 5 参
```

信封规则（4 份浏览器样本 + 本地全部满足）：

```
bx_et = 'h' + base64url(payload, 无填充) + '.' × pad
pad = (3 - payloadBytes % 3) % 3       // 末尾 '.' 就是普通 base64 里 '=' 的替代
字母表 A-Za-z0-9-_，无内部点
```

`et_f.js` 自己挂到 `window.__awsc_et__`，**不依赖 baxia / mtop / awsc**，可独立加载。

**不依赖服务端种子**：首次调用即出值。页面 hostname 影响内容与长度（`s.taobao.com` 269 / `www.taobao.com` 265 / `h5api.m.taobao.com` 281）；真实交互事件也影响（注入 200 次 mousemove：389→397）。

---

## 已验证定位路径（按当前目标核对后再用）

```
步骤 1: launch_browser + network_capture(start, capture_body=True) → navigate 目标页
        scripts(action='list') 找 SDK 体积特征，确认 fireyejs / collina / et_f / baxiaCommon / mtop 在场

步骤 2: 主世界探测调用面
        evaluate_js("Object.getOwnPropertyNames(window).filter(k=>/baxia|awsc|um|sec/i.test(k))", world="main")
        → __baxia__ / AWSC / AWSCInner / securitySDK / __sec_sdk_ins

步骤 3: 拿 fyObj 的全部成员
        evaluate_js("Object.getOwnPropertyNames(window.__baxia__.getFYModule.fyObj)", world="main")
        → 11 个键 + ver/jsv/load 字段

步骤 4: 直接调 getFYToken / getUidToken 验证出值格式（不要先去读混淆源码）

步骤 5: 【关键】按 appId 分别做消融，先确认这个参数到底要不要算
        对每个候选 appId：fast-load / 不带该参数 / 随机值 / 真值 四组对照
        —— 本次 34385 前三组全 SUCCESS，只有 44720 需要真值

步骤 6: 确认门槛在会话还是签名
        逐项删除 cookie（每次只去一项、保留其余）→ 定位唯一敏感项（本次是 cna）
        再把该敏感项换成随机值 → 观察错误码是否从风控层升级到设备层

步骤 7: 只对"真校验"的 appId 做补环境还原
        R3：vm/jsdom 里直接跑未修改的 fireyejs / et_f.js，按报错顺序补环境

步骤 8: 在线验收必须是端到端 SUCCESS，不能拿"长度一致"当标准
```

---

## 还原代码模板

### 核心：sign

```javascript
const crypto = require('crypto');
const md5 = s => crypto.createHash('md5').update(s, 'utf8').digest('hex');

function buildSignedQuery({ cookieObj, data, appKey = '12574478', jsv = '2.7.4', api }) {
  const token = (cookieObj['_m_h5_tk'] || '').split('_')[0] || '';
  const t = String(Date.now());
  const sign = token ? md5(`${token}&${t}&${appKey}&${data}`) : '';
  return { jsv, appKey, t, sign, api, v: '2.0', data };
}
```

### 核心：baxia 取值（浏览器侧，用于取对照样本）

```javascript
// world="main"
const fy = window.__baxia__.getFYModule;
const bxua = fy.getFYToken(unsignedUrl);   // 一次性！取完必须立刻用
const umid = fy.getUidToken();
const et   = window.etSign(unsignedUrl);
```

### 环境补丁（et_f.js 踩坑后必需的四项）

```javascript
// 1. getElementsByTagName 必须返回真元素，否则 reading 'style' / 'onwheel' in undefined
document.getElementsByTagName = (tag) => {
  if (tag === 'head' || tag === 'body') return [realElement(tag)];
  return [];
};

// 2. HTMLAnchorElement —— SDK 用游离 <a> 规范化 URL
global.HTMLAnchorElement = class HTMLAnchorElement extends HTMLElement {};

// 3. 【最隐蔽】Image 必须在 src 赋值后异步触发一次 onload
//    否则不报错、静默卡死：__awsc_et__ 永远只有 {ver, jsv}，etSign 永远不挂载
global.Image = class Image extends EventTarget {
  set src(v) { this._src = v; setTimeout(() => this.onload && this.onload(), 0); }
  get src() { return this._src; }
};

// 4. document.cookie 需要完整 getter/setter 字符串语义
```

### fireyejs 关键补丁

```javascript
// 唯一硬依赖：关掉就 a[8][Ae] is not a function
window.matchMedia = (q) => ({
  matches: false, media: q,
  addListener() {}, removeListener() {},
  addEventListener() {}, removeEventListener() {},
});
```

---

## 🚫 禁动清单

### ❌ 禁动对象 1：拿着 SDK 名就直接开始脱壳

- **理由**：`bx-ua` 由 `fireyejs` 生成，与同目录的 `um.js` 无关。两者都在 `AWSC/` 下、都是 JSVMP、都出 `T2gA` 形态的 token，极易混淆。按 `um.js` 做了一整轮补环境，结论是"init 回调永不触发"，方向根本错了。
- **正确做法**：先读 `getVersion()`。`234` → fireyejs；`107.85` → um.js。再用 `Object.getOwnPropertyNames` 看有没有 `getFYToken`。

### ❌ 禁动对象 2：把「长度对齐」当验收标准

- **理由**：本地 `bx-ua` 1256~1300 字符、浏览器 1656~1684；本地 `bx_et` 349、浏览器 393。差 20~25% 但服务端照样 `SUCCESS`。两个子任务都在这上面纠结过，各自写了 INERT 消融表证明"长度补不齐"。
- **正确做法**：只认在线 `SUCCESS`。本地载荷短说明少了引擎运行期记录，但只要服务端不逐字节校验就不影响可用性。

### ❌ 禁动对象 3：裁剪 cookie 到"最小集"

- **理由**：只剩 `cna`、或 `cna + _m_h5_tk` 时反而 `RGV587`；而"整套 25 项、每次只删一项"全部 SUCCESS。服务端判的是整套 cookie 的一致性，不是白名单单点校验。
- **正确做法**：整套照搬。要减只能在整组之上做单变量消融，不要凭直觉留两三个字段。

### ❌ 禁动对象 4：用登录态"换"数据

- **理由**：登录只做一件事——把 `cna ↔ unb` 绑定，给设备补信用。绑完退出登录账号照样能用。用主号登录采集设备，等于把主号钉在这个设备的封禁风险上。
- **正确做法**：cna 只绑一次性小号；或干脆用一个有历史信用的老 cna，全程不登录。

### ❌ 禁动对象 5：假设"换 IP 就要重新播种"

- **理由**：实测同一 cna 从荷兰 IP 换到中国 IP，首击只返回 `FAIL_SYS_TOKEN_EXOIRED`（令牌层），刷新 token 后 `SUCCESS`，`risk=0`。设备层没有被否定。
- **正确做法**：跨 IP 只需实现 `Set-Cookie` 吸纳 + 自动重试，不必为每个 IP 单独养 cna。

---

## 踩坑记录

| # | 坑 | 现象 | 解决方法 |
|---|---|---|---|
| 1 | 把 `fyObj` 当成 um.js 实例 | `getVersion()` 是 234 但 um.js 返回 107.85，导出面对不上 | 按版本号 + 导出键定位到 fireyejs |
| 2 | `Image` 不触发 `onload` | `__awsc_et__` 永远只有 `{ver, jsv}`，`etSign` 不挂载，**且不报错** | 轮询 `typeof window.etSign`；补异步 onload |
| 3 | `getElementsByTagName('head')` 返回空 | `reading 'style'` / `'onwheel' in undefined` | 返回真元素 |
| 4 | 只留 cna 反而失败 | `RGV587`，而全套 25 项成功 | 不裁剪，整套搬运 |
| 5 | 重放成功请求 | `FAIL_SYS_ILLEGAL_ACCESS` | `bx-ua` 一次性，每次现算 |
| 6 | 跨 IP 首击判成"设备被封" | 看到失败就换 cna，白白浪费 | 看错误码层级：`TOKEN_EXOIRED` 是令牌层，刷新即可 |
| 7 | 用 `api.ipify.org` 查 IP | DIRECT 模式下国内不可达，误判"断网" | 换 `myip.ipip.net` 多源回退 |
| 8 | 当 body 里出现"请稍后重试"就以为被限流封号 | 同一 cna 停 30~45s 后 `SUCCESS` 恢复 | 短时频控可恢复；`FAIL_SYS_USER_VALIDATE` 才是设备级不可逆 |

---

## 假设与纠偏

| 当时的假设 | 推翻它的证据 | 现在的结论 |
|---|---|---|
| `fyObj` 是 um.js（WebUMID）的实例 | `getVersion()`=234 vs um.js 的 107.85；um.js 导出面无 `getFYToken` | 生产者是 `fireyejs 1.234.37` |
| `bx-ua` 是硬门槛，商品流必须算 | appId=34385 上 `fast-load` / 不带 / 随机值 全部 `SUCCESS` | 门槛是 `cna` 信用，不是签名 |
| 新设备必须"养"很久才有信用 | 能过的 cna 是当天生成的（`__ETAG__CNA__ID__` 前缀 `YYYYMMDD` 就是当天） | 登录一次即上信用 |
| 登录后才能看商品 | 退出登录后同一 cna 仍能拿 48 条 | 登录只是绑定动作，不是权限开关 |
| 本地载荷短 → 一定不合格 | 349 字符的 `bx_et` 与 1256 字符的 `bx-ua` 均 `SUCCESS` | 长度不参与校验 |
| 换 IP 会触发设备风控 | 只返回 `FAIL_SYS_TOKEN_EXOIRED` | cna 不绑 IP |
| Chrome 的 CDP 检测是主要障碍 | 换 Camoufox（Firefox）后拦截形态变成 `RGV587`，与 CDP 无关 | 障碍在设备信用，不在自动化标记 |

---

## 变体说明

| 变体 | 差异点 | 影响 |
|---|---|---|
| A `appId=34385` 商品流 | 48 条/页，支持 `page/n/tab/sort` | 不需要签名，`fast-load` 即可 |
| B `appId=44720` 联想词 | `params={"q":"..."}` | 必须真 `bx-ua`，一次性 |
| C `recommendstream/1.0` | `dataType=stream&method=post`，走 fetch | 未深入，流式通道 |
| D 1.0 版本接口 | `type=originaljson` + POST，带 `bx-umidtoken`/`bx_et` | 表现与 2.0 不同，需单独验证 |

---

## 关键经验总结

### 1. 先问"这个参数要不要算"，再问"怎么算"

同一 api 名在网关里被几十个业务复用，靠 `data.appId` 分流，校验强度各不相同。本次 `34385` 对 `bx-ua` 完全不校验（存在性、内容都不校验），而 `44720` 真校验。**做一次四组消融（真值/fast-load/不传/随机）只要 4 个请求，能省掉整个补环境工程。**

### 2. 错误码的层级比错误码本身更有信息量

`FAIL_SYS_ILLEGAL_ACCESS`（参数层）→ `RGV587`（风控层）→ `FAIL_SYS_USER_VALIDATE`（设备层）→ `FAIL_SYS_TOKEN_EXOIRED`（令牌层）。看到失败先归层：令牌层刷新即可，设备层才需要换 cna，参数层才需要改签名。把 `TOKEN_EXOIRED` 当成"设备被封"会白扔一个可用 cna。

### 3. 设备信用是"身份"问题，不是"算法"问题

`cna` 是服务端签发的设备主键，前端只读写不生成。信用在服务端累计，字符串本身无意义。所以"离线造一个有信用的 cna"在原理上不成立；但"登录一次把新 cna 绑上去"成本极低，且绑完可以退出登录。

### 4. 混淆 SDK 的版本号是最快的身份判据

`AWSC/` 下的 JSVMP 不止一个。`getVersion()` 返回值直接对应签名前缀（`234!` ↔ `1.234`），比读混淆源码、比体积比对都快。

### 5. 补环境时优先找"自带报错打点"的 SDK

`et_f.js` 内置 `//acjs.<vendor>/error?v=et_h156`，每报一次就精确指出缺哪项。按报错顺序补比盲补高效得多。**但要小心静默失败**：`Image.onload` 不触发时一句错都不报，只能靠轮询导出面发现。

---

## 可验证事实清单

- [ ] `bx-ua` 前缀 `234!`，浏览器长度 1600±100，字符集 `A-Za-z0-9+/=`
- [ ] `bx-umidtoken` 以 `T2gA` 开头，68 字符，末尾 `=`
- [ ] `bx_et` 以 `h` 开头，Base64url 无填充，末尾 `.` 数量等于 `(3 - bytes%3)%3`
- [ ] `window.__baxia__.getFYModule.fyObj.getVersion() === 234`
- [ ] `fyObj` 自有属性包含 `getFYToken/getUidToken/init/UBInit/getUBHeader/resetSA/startRecord/ver/jsv/load`
- [ ] `sign === md5(_m_h5_tk.split('_')[0] + '&' + t + '&12574478&' + data)`
- [ ] `cna` cookie 的 `expires_in` 约 3.45e7 秒（≈400 天）
- [ ] `localStorage["__ETAG__CNA__ID__"]` 形如 `YYYYMMDD_<urlencode(cna)>`
- [ ] 同 cna 换出口 IP 后首击错误码是 `FAIL_SYS_TOKEN_EXOIRED`，不是 `RGV587`
- [ ] 成功用过的 `bx-ua` 重放必得 `FAIL_SYS_ILLEGAL_ACCESS`
