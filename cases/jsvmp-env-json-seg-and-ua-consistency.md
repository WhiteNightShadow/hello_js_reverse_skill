# JSVMP + 环境 JSON 段自定义编码 + **请求头 UA 与签名内嵌 UA 一致性**

> 难度：★★★★★
> 还原方案：E（jsdom 环境模拟）出签名 + curl_cffi 传输；兜底 D（页内签名）
> 实现语言：双语言（Node.js 出签名 / Python 发请求）
> 最后验证日期：2026-12-05
> 平台类型：通用（已脱敏）
> 适用范围：某电商站点 PC 首页 Feed 接口（`https://[API_HOST]/?functionId=[FUNCTION_ID]`）；签名 SDK `[SDK_A]`（234154B）与 `[SDK_B]`（236680B）；签名参数版本 **5.3**；2026-12-04 ~ 12-05 的线上行为
> 到达层级：**S3（纯协议命中目标数据，9 页 217 条）**；S4 受速率门限约束
> 失效条件：签名参数升版、`[FIELD_ORDER_KEY]` 字段序变化、SDK 字符串表密钥轮换、网关改为校验更多环境位、或对 UA 之外的传输特征加严

本案例的结论只对上述范围成立，不是全局规则。

**脱敏约定**：`[SITE]` 站点、`[API_HOST]` 接口域名、`[FUNCTION_ID]` 业务接口名、`[SIGN_PARAM]` 签名参数名、
`[SDK_A]/[SDK_B]` 两个签名脚本、`[RAC_MODULE]` 指纹采集脚本、`[SIGN_INSTANCE]` 已初始化的签名对象、
`[FIELD_ORDER_KEY]` SDK 自报字段序的键名、`[ALGO_CACHE_KEY]` 服务端下发算法块的缓存键、
`[COOKIE_EID]/[COOKIE_UID]` 两个关键 Cookie、`[HELPER_STORE]` 指纹缓存全局对象。

---

## 技术指纹（候选线索）

### JS 特征
- [x] `[SDK_A]` / `[SDK_B]` 单文件 200KB+，**`for(;;)+switch(n[y++])` 扁平化分发**（每个函数是一个小 VM）
- [x] 字符串表用 `_4uhwe` / `_4ekgx` / `_4xocz` 这类 **XOR 常量解码器**（同一站点不同模块密钥不同：**2 / 13 / 25**）
- [x] 全局暴露 `[SIGN_CLASS]`（类）与 **[SIGN_INSTANCE]（已初始化的活实例）**
- [x] `[SIGN_INSTANCE].signSync()` 返回值里带 **`[FIELD_ORDER_KEY]: "appid,body,client,clientVersion,functionId,t"`** —— **SDK 自报签名字段序**
- [x] `[SIGN_INSTANCE].__genKey(tk,fp,ts,ai,algo)` —— 遗留的调试函数，直接暴露 token 派生形式
- [x] 另有 `[RAC_MODULE]`（约 155KB）—— **真正做 canvas/WebGL/行为埋点采集的模块**

### 参数特征
- `[SIGN_PARAM]`：**10 段，`;` 分隔**（同站旧版是 7 段）
  ```
  [yyyyMMddHHmmssSSS] ; [FP] ; [SDK_APPID] ; tkNN… ;
  [64hex 签名] ; 5.3 ; [毫秒时间戳] ; [环境载荷 700~830] ;
  [64hex 派生] ; [固定前缀]-b…[固定后缀]
  ```
  | 段 | 含义 |
  |---|---|
  | 1 | `yyyyMMddHHmmssSSS`（每次现算；与 seg7 有固定数秒偏移） |
  | 2 | 指纹（localStorage 中 `[ALGO_CACHE_KEY]` 的同族缓存 `WQ_*_vk`） |
  | 3 | **SDK 内部 appId（形如 `b5216`）**，不是站点 appid |
  | 4 | token（`tkNN…`，见"加密方案"） |
  | 5 | 签名（64 hex） |
  | 6 | 版本号 |
  | 7 | 签名时刻毫秒 |
  | 8 | **环境载荷**（自定义 base64 变体，包裹 `JSON.stringify(obj,null,2)` 的**缩进 JSON**） |
  | 9 | 派生哈希（64 hex） |
  | 10 | 固定前缀 + **全程恒定的后缀** |
- `x-api-eid-token`：= Cookie **`[COOKIE_EID]`** 的值
- `uuid`：= Cookie **`[COOKIE_UID]`** 的值

### 请求特征
- 首屏并发 20+ 个接口，**只有 `[FUNCTION_ID]` 给商品数据**
- 页面加载期先做一次风控握手（一个 POST 到 `[API_HOST]` 根路径 + 一个 `[RISK_HOST]/jsTk.do`）
- 商品列表项 45 个字段，**商品标题是单字母字段 `t`**（键名过滤 `name|title` 会漏掉）

### 反调试特征
- `navigator.webdriver` / `callPhantom` / `_phantom` / `__playwright__binding__` / `Cypress`
- `Function.prototype.toString` 原生性、`document.all` 可检测性、`window.window === window`
- Node/Deno/Bun 特征探测（`typeof process/Deno/Bun`）
- **未消费的签名值会被判异常** → 被重定向到风控验证页

### 混淆类型
JSVMP（for+switch 扁平化）+ 字符串表 XOR 混淆 + 自定义 base64 变体 + 字节重排

---

## 问题定位记录

```
现象：离线/Node 发出的业务接口一律 HTTP 403 / 0 字节（静默拒绝）；
      而同一份签名值在浏览器页面内 fetch 立即 200 / 112380 字节。
失败层：**传输 + 请求形态**（不是动态值）。依据：
  · 浏览器全部段 + 我们的 seg5 → 200（签名算法正确）
  · 页面签名 → 本地 Node 发（102ms 龄）→ 403
  · 页面签名 → Python curl_cffi（firefox 指纹，179ms）→ 403
  · 再试 firefox147/144/135、chrome146/142、safari260 六种 TLS 档位 → 全 403
  · **强制 UA = 与 seg8.sua 一致（同版本号）→ 200**  ← 单变量翻转
路线：R3（jsdom 跑原 SDK）+ 传输侧 TLS 仿真；外部依赖：一次浏览器会话提供的
      fp / token / 算法块 / 整份 Cookie。
结论强度：**证明**（同一份签名值双传输对照，单变量翻转 403→200）。
```

---

## 加密方案

- **算法**：`seg5 = SHA256(...)`，输入由 **`HmacSHA256` / `SHA256` / `MD5` 三路对一个约 138 字符 msg 计算**后拼接；SDK 内部这几个哈希**不是标准实现**（Node 标准库对同一输入结果不同）
- **密钥来源**：token（`tkNN…`）既作 HMAC key，也是 msg 前缀
- **token 族别**：`[ALGO_CACHE_KEY]`（服务端下发，约 401 字符，按指纹键控）**决定** `tk03`（可验证）还是 `tk06`（本地兜底、服务端不认）。**外部注入 `_token` 无效** —— SDK 会按算法块重新派生，只能用 getter/setter 冻结或直接灌算法块。
- **加密流程**：
  1. `msg = token + fingerprint + seg1 + "47" + appId + 6 位随机串`（实测 138 字符）
  2. 三路哈希（HmacSHA256(msg, token) / SHA256(msg) / MD5(msg)）
  3. 与 `appid:…&body:…&client:pc&clientVersion:1.0.0&functionId:…&t:…` 拼接再哈希 → seg5
  4. `seg8 = 自定义base64( JSON.stringify(envObj, null, 2) )` —— **是缩进 JSON，不是紧凑 JSON**
- **签名结构**（非可直接复算）：`[SIGN_PARAM] = f1;fp;appid;token;sign;ver;ts;envBlob;hash;tail`

### seg8 明文（环境载荷）字段映射 —— 全部经扰动法实测

| 字段 | 来源 |
|---|---|
| `sua` | `navigator.userAgent` 去掉 `Mozilla/5.0 (` |
| `pf` | `navigator.platform` |
| `ccn` | `navigator.hardwareConcurrency` |
| `extend.wd` | `navigator.webdriver` |
| `extend.l` / `extend.ls` | `navigator.languages` / `plugins.length`（空为 -1） |
| **`extend.bu3`** | **`document.head.childElementCount`** |
| **`extend.bu6`** | **`document.body.childElementCount`** |
| `extend.bu4` | `window.window === window` |
| `extend.bu7` | 正则判 `toString(){[native code]}` 是否被篡改 |
| `extend.bu8` | `HTMLAllCollection`（`document.all` 可检测性） |
| `extend.bu5` | 调用栈含自动化框架关键字 |
| `extend.wk` | UA 含 headless/自动化框架标识 |
| `extend.bu1` | SDK 版本号 |
| `extend.bu12` | 时区 `getTimezoneOffset()/60` |
| `extend.bu13` / `bu14` | 来自 `[HELPER_STORE]` 中的行为标签缓存（数组拼接值 / `pLabel`） |
| `canvas` / `webglFp` | canvas / WebGL 指纹摘要（32 hex，设备相关） |
| `random` / `extend.random` / `bu14` / `t` | 每次随机/时间 |

**关键判据：服务端并不校验 `canvas` / `webglFp` / `bu13` 的具体值。** 我们这两项与浏览器不同，照样 200。

---

## 已验证定位路径

```
步骤 1: 抓包定位接口 —— 首屏 20+ 接口里只有 [FUNCTION_ID] 带业务数据
步骤 2: 主世界取全局 —— evaluate_js(world="main") 读 [SIGN_INSTANCE] / [SIGN_CLASS]
        → [SIGN_INSTANCE] 是活实例，signSync() 的返回值自带 [FIELD_ORDER_KEY]（字段序）
步骤 3: 记录 golden 样本 —— 用页面 signSync 出 (t, body, sign) 三元组，离线逐段比对
步骤 4: 拿明文而非破算法 —— instrumentation(action='install', inject=[...])
        在编码器入口 `var m=[];var j=471;` 之后插入探针，把 WordArray 输入转字符串
        **必须导航/reload 之前装**；装晚了采集模块已跑完并缓存，读到空数组
步骤 5: 字段语义用「数量维度扰动」定位 ——
        给 jsdom 加 N 个 <script> → bu3 = 3+N ⇒ bu3 = head.childElementCount
        给 body 加 N 个 <iframe>/<img> → bu6 = 1+N ⇒ bu6 = body.childElementCount
步骤 6: 环境读取用引擎级追踪 —— launch_browser(enable_trace=true) 后
        trace_property_access(action='query', mode='summary') 给出 SDK 真实读取的
        50 个属性 + 引擎源码位置（document.cookie 2431 次 / innerHeight 694 次 …）
步骤 7: 反检测位清零 —— markNative / document.all 不可检测 / 删 callPhantom/_phantom
步骤 8: **传输层对照** —— 同一份签名值：页内 200 / Node 403 / curl_cffi 六档全 403
步骤 9: **UA 与 seg8.sua 对齐 → 200**（决定性单变量）
```

---

## 还原代码模板

### 核心链路（双语言）

```javascript
// Node：本地签名服务（jsdom 跑原 SDK，无浏览器）
import { createSigner } from './signer.mjs';
const signer = createSigner({
  sdk: '[SDK_A].js',
  ua: SESSION_UA,            // ★ 必须 = 该会话 seg8 里 sua 对应的完整 UA
  fingerprint: SESSION_FP,   // localStorage 里 WQ_*_vk
  token: SESSION_TOKEN,      // tkNN…
  appId: SDK_APPID,
  cookies: COOKIE_HEADER,
  profile: { headChild: 32, bodyChild: 22, plugins: 5, hc: 32 },
  racPath: '[RAC_MODULE].js',   // 不跑采集模块则 webglFp 为空串
});
const body = JSON.stringify({ page, pagesize: 25, area: '', source: 'pc-home', kuangjia: 1, notJsonp: true });
const t = Date.now();
const res = signer.signSync({ appid: WEB_APPID, client: 'pc', clientVersion: '1.0.0',
                              functionId: '[FUNCTION_ID]', body, t });
const sign = res[SIGN_PARAM_FIELD];   // 取签名参数（参数名按脱敏约定）
```

```python
# Python：传输（TLS/HTTP2 指纹仿真 + UA 强一致）
from curl_cffi import requests as creq
qs = urlencode({"appid": WEB_APPID, "client": "pc", "clientVersion": "1.0.0", "t": str(t),
                "uuid": cookie["[COOKIE_UID]"], "body": body, "functionId": "[FUNCTION_ID]",
                SIGN_PARAM_FIELD: sign, "x-api-eid-token": cookie["[COOKIE_EID]"], "loginType": "3"})
headers = {
    "user-agent": SESSION_UA,          # ★ 与 seg8.sua 一致，否则 403
    "x-referer-page": "https://[SITE]/", "x-rp-client": "[RP_CLIENT]",
    "origin": "https://[SITE]", "referer": "https://[SITE]/",
    "sec-fetch-dest": "empty", "sec-fetch-mode": "cors", "sec-fetch-site": "same-site",
}
r = creq.get("https://[API_HOST]/?" + qs, headers=headers,
             impersonate="firefox147", timeout=20)
```

### 环境补丁（关键几条）

```javascript
// 1) seg8 的两个"计数位"要用真实 DOM 元素凑，而不是伪造 getter
while (document.head.childElementCount < 32) document.head.appendChild(document.createElement('meta'));
while (document.body.childElementCount < 22) document.body.appendChild(document.createElement('div'));

// 2) 反检测：必须让 `in` 为 false，仅 delete 不可靠
Reflect.deleteProperty(window, 'callPhantom');
Reflect.deleteProperty(window, '_phantom');
// 断言：'callPhantom' in window === false

// 3) document.all 要"不可检测"（typeof === 'undefined' 且 == null）
//    见 references/jsdom-env-patches.md §1.3（%GetUndetectable + 原型 Proxy）

// 4) 采集模块必须在主 SDK 之前 win.eval(racSource)，
//    且 [HELPER_STORE] 缓存要在它 **之后** 注入（它自己会创建/覆盖该全局）
```

---

## 🚫 禁动清单

### ❌ 禁动对象 1：外部注入 `_token`
- **理由**：`[SIGN_INSTANCE]._token` 只是"当前 token"，seg4 的实际值由内部按指纹从
  `[ALGO_CACHE_KEY]` 算法块重新派生。直接赋值 / 用 getter 冻结都不会改变 seg4。
- **正确做法**：把服务端下发的算法块灌进 localStorage，让 SDK 自己算出可验证的那一族 token。

### ❌ 禁动对象 2：把 `canvas` / `webglFp` 换成浏览器实抓值
- **理由**：这两项是设备相关熵值，服务端不校验具体值（实测与我们不同的值照样 200）。
  为它去装原生 GPU 渲染库、或去 hook `readPixels` 取像素，都是**无效投入**。
- **正确做法**：只要非空、格式合法（32 hex）即可；`webglFp` 为空串会露馅，跑过采集模块就有值。

### ❌ 禁动对象 3：PC 详情页取标题
- **理由**：PC 详情页被反爬，只返回 35KB 通用页，`<title>` 是站名而非商品名。
- **正确做法**：**根本不用详情页** —— 列表项的 `t` 字段就是标题。

### ❌ 禁动对象 4：用「键名包含 name/title」筛字段
- **理由**：标题字段名是单字母 **`t`**，会被这种过滤器整体漏掉，导致误判"接口不返回标题"。
- **正确做法**：先打印**全部字段名**再判断；或直接按已知业务字段名取值。

---

## 🌐 UA 分支矩阵

### UA 分支 1：Firefox 系（本案例基线）
**必补**
- `user-agent` 必须与 `seg8.sua` 对应 —— 签名时用的 UA 与发送时的 UA **逐字符一致**
- `navigator.platform` / `oscpu` / `hardwareConcurrency` / `plugins.length` 与 `extend.pf/ccn/ls` 对齐
- TLS 指纹需仿真（`curl_cffi impersonate="firefox147"` 或等效）
**禁补**
- 不要让 HTTP 库的档案 UA 覆盖你的请求头（它的档案 UA 版本号与你的签名不一致 → 403）

---

## 踩坑记录

| # | 坑 | 现象 | 解决方法 |
|---|---|---|---|
| 1 | **UA 与签名内嵌 UA 不一致** | curl_cffi 六种 TLS 档位全 403，页面内 200 | 强制 `user-agent` = 签名里 `sua` 对应的完整 UA |
| 2 | 未消费的签名值 | 连调 `signSync` ~10 次不发 → 被重定向到风控页；清 Cookie 无效 | 签名即取即用，一值一次，30s 内发出；**换 OS 指纹重开浏览器换身份** |
| 3 | `instrumentation inject` 装晚了 | 探针全局变量为空数组 | 路由必须在**导航/reload 之前**装 |
| 4 | `hook_function` 装晚了 | trace 拿到空数组 | 采集模块在页面加载期就跑完，hook 必须 `persistent=true` 且 reload 前装 |
| 5 | `trace_property_access` 不可用 | `engine_trace_not_available` | `launch_browser(enable_trace=true)` 才启用 |
| 6 | 字符串表提取括号配对错位 | 只解出 71/353 项 | 括号配对必须**跳过字符串字面量内部**的 `]`/`}`（`dec("]")` 会让计数器错位） |
| 7 | 缩进 JSON 被当成紧凑 JSON | 长度对不上（597→796 vs 800） | 明文是 `JSON.stringify(obj,null,2)`；末尾不足 3 字节要**补满 3**（不是补 0） |
| 8 | 采集模块的定时器挂住进程 | Node 脚本跑完不退出 | `win.close()` + `process.exit(0)` |
| 9 | 当前 jsdom 不导出 `ResourceLoader` | `does not provide an export named 'ResourceLoader'` | 该版本只有 `JSDOM/VirtualConsole/CookieJar/requestInterceptor/toughCookie` |
| 10 | 用 PowerShell 往返改含中文的文件 | 中文变乱码 | 用文件读写工具直接写，别走 `Get-Content \| Set-Content` |
| 11 | GBK 控制台打印 emoji/￥ | `UnicodeEncodeError: 'gbk'` | `sys.stdout.reconfigure(encoding="utf-8")` 或只用 ASCII |
| 12 | 端口被旧服务占用 | 新服务 `EADDRINUSE`，请求打到旧服务返回旧响应 | 换端口 + 先停旧进程 |
| 13 | 分支工作区有他人未提交改动 | 直接 commit 会带进无关文件 | 用 `git worktree add <dir> origin/main -b <branch>` 拉干净树，只放自己的文件 |

---

## 假设与纠偏

| 当时的假设 | 推翻它的证据 | 现在的结论 |
|---|---|---|
| 403 是 seg8 内容不对（canvas/webglFp/bu13） | 浏览器全部段 + 我们 seg8 → 403；但**强制 UA 对齐后我们的值也 200** | 内容是次要的，**UA 一致性**才是门 |
| 403 是 TLS 指纹（换 6 种 impersonate 全失败） | 换指纹无效，换 UA 立即 200 | TLS 是必要条件但**不充分**，UA 绑定了签名 |
| `signSync` 内部哈希是标准 SHA256 | Node crypto 对同 msg 结果不同 | SDK 内部改写，**不实现算法、直接跑 SDK** |
| seg8 明文是紧凑 JSON | 抓到的明文含换行与两空格缩进 | 是 `JSON.stringify(obj,null,2)` |
| 业务接口不返回商品标题 | 列表项的 `t` 字段就是标题，74/74 命中 | 标题字段是单字母 `t`，别用键名过滤 |
| 需要详情页补标题 | 列表自带标题，覆盖 100% | 省掉每 SKU ~250KB |
| 检测位只能靠猜 | 解出字符串表（353 项）后直接看清检测项 | 先解字符串表，再谈补环境 |

---

## 变体说明

| 变体 | 差异点 | 影响 |
|---|---|---|
| 同签名方案 **4.x**（更早线上版本） | 7 段；公开资料齐；token/指纹可写死 | 本案例的 10 段/`tk03` 机制不适用 |
| 同签名方案 **5.2.x**（公开文章版本） | 自定义 base64 字符集为 `hgfedcbaZYXW…`；`extend` 无 `bu13` | 本案例解出的 5.3 字符集是同一字母环的另一旋转 |
| `itemType` 不同的卡片 | 部分列表项非商品（广告/视频），`sku` 为空 | 采集时按 `sku` 非空过滤；实际损失 ~1~2 条/页 |

---

## 环境检测差异表

| 检测点 | 真实浏览器值 | 模拟环境原始值 | 修复方式 |
|---|---|---|---|
| `extend.wk` | 0 | 64 | `Reflect.deleteProperty` 掉 `callPhantom`/`_phantom` 并断言 `in === false` |
| `extend.bu4` | 0 | 8 | `markNative` 三层防御，`toString` 输出 Firefox 多行格式 |
| `extend.bu7` | 0 | 1 | 同上（函数保护检测） |
| `extend.bu8` | 0 | 1 | `document.all` 做成不可检测态 |
| `extend.bu3` | 33 | 3 | 用真实 `<meta>` 元素把 `head.childElementCount` 补到 32~33 |
| `extend.bu6` | 22 | 1 | 用真实 `<div>` 把 `body.childElementCount` 补到 22 |
| `extend.ls` | 5 | 3 | 插件数组补到 5 项（名称与目标浏览器一致） |
| `ccn` | 32 | 16 | `hardwareConcurrency` 对齐 |
| `webglFp` | 32 hex | 空串 | 在主 SDK 之前 `win.eval(采集模块)` |
| `sua` | `Windows NT 10.0; Win64; x64; rv:[VER].0` | HTTP 库档案自带 UA（版本号不符） | **请求头 UA 必须 = 签名时 UA** |

---

## 关键经验总结

### 1. 403 的最后一公里常常是「请求头与签名内嵌值的自洽」，不是算法
本案例把签名算法完全跑对了（浏览器全部段 + 我们的 seg5 → 200），环境段也结构一致，
但换到非浏览器客户端仍 403。真正的单变量是：**签名里的环境段嵌着 UA，
发送时的 `User-Agent` 必须与之逐字符一致**。
排查顺序建议：先做「同一份值、两种传输」的对照（页内 vs 本地），
锁定是传输层后，再逐个对齐「请求里所有能与签名内容对上的字段」（UA 优先）。

### 2. 不要破编码，去拿明文
自定义 base64 变体（字节重排 + 块反转 + 自定义字母表）静态爆破命中率低且易走偏。
正确路径是**源码注入探针**：在编码器入口插一行把输入 dump 出来 ——
一次成功就能拿到完整明文，随后一切差异比较都变成字段级 diff。
同理，环境读取用 `trace_property_access`（引擎级、不可被检测）比源码插桩更稳：
源码插桩会改变 VMP 执行顺序导致签名失败（实测 `rewrite_member_access` 后 `signSync` 抛错）。

### 3. 计数型字段用「数量扰动」定位，比逐字段猜快一个数量级
`bu3`/`bu6` 这类看似无规律的整数，通过「加 N 个元素看数值变化」即可确定：
`bu3 = head.childElementCount`、`bu6 = body.childElementCount`。
同时验证了必须用**真实 DOM 元素**凑数（伪造 getter 不生效，会被内部一致性检查拦掉）。

### 4. 服务端只校验它真正需要的东西
`canvas`/`webglFp`/`bu13` 与浏览器完全不同，仍 200。为它们投入原生渲染库或 hook 像素回读
是无效投入。**判断方法**：用「浏览器全部段 + 我们的某一段」替换实验，看哪一段真的翻转结果。

---

## 可验证事实清单

> 下次同站分析（尤其升级后）逐条 verify；变化的事实就是当天的工作范围。

- [ ] `[SIGN_INSTANCE].signSync()` 返回值带 `[FIELD_ORDER_KEY]` 且为 `appid,body,client,clientVersion,functionId,t`
- [ ] 全局 `[SIGN_INSTANCE]` 是已初始化实例（有 `_fingerprint` / `_token` / 版本号）
- [ ] 签名参数为 **10 段**，第 10 段以**恒定后缀**结尾
- [ ] 第 3 段是 SDK 内部 appId（形如 `b5216`），与站点 appid 不同
- [ ] 服务端下发算法块 `[ALGO_CACHE_KEY]`（约 401 字符，按指纹键控），token 前缀 `tk03`
- [ ] `seg8` 明文是 `JSON.stringify(obj,null,2)` 缩进 JSON，字段含 `sua/pp/extend/pf/random/v/bu4/canvas/webglFp/ccn/bu14/t/fp`
- [ ] `extend` 含 `wd,l,ls,wk,bu1,bu3,bu4,bu5,bu6,bu7,bu8,bu10,bu11,bu12,bu13,bu15`
- [ ] **请求 `User-Agent` 必须与 `seg8.sua` 一致**，否则 403
- [ ] TLS 需仿真（`curl_cffi impersonate="firefox147"` 可用）
- [ ] 业务接口的列表项 `t` 字段是商品标题；商品元信息 map 只有 `shop_id`/`isSelfSku`
- [ ] `x-api-eid-token` = Cookie `[COOKIE_EID]`；`uuid` = Cookie `[COOKIE_UID]`
- [ ] 连续请求约 9 页后出现 403（速率门限），`delay >= 2.5s` 更稳
