# 多段式签名中的自定义编码环境载荷、DOM 数量扰动定位与请求头 UA 自洽校验

> 难度：★★★★★
> 还原方案：R3（`jsdom` 运行原始签名与采集 SDK）+ TLS 指纹模拟且强制请求头 `User-Agent` 与签名内嵌 UA 逐字符一致
> 实现语言：双语言（Node.js 本地出签 / Python TLS 客户端发送）
> 最后验证日期：2026-12-05
> 平台类型：通用（已脱敏）
> 适用范围：携带分号多段式动态令牌（含主签名摘要段、动态算法派生票据段与自定义编码环境 JSON 段）的 Web 列表接口；MCP v1.14.0
> 到达层级：S3（独立无浏览器协议链路连续翻页命中真实业务数据）；S4 受单会话请求速率门限约束
> 失效条件：令牌分段版式升级、参与摘要的业务字段序变更、本地存储算法描述块派生规则轮换，或网关新增对高熵渲染摘要值的强校验

本案例的结论只对上述范围成立，不是全局规则。下文采用中性占位符指代协议要素：

| 占位符 | 含义说明 |
|---|---|
| `FEED_EP` | 承载核心列表数据的业务接口（首屏并发二十余条请求中唯一返回目标实体列表的接口） |
| `MULTI_SIG` | 以固定分隔符拼接的多段式请求签名串（含时间戳段、设备指纹段、SDK 应用标识段、派生票据段、主摘要段、版本段、环境载荷段与校验尾段） |
| `SIGNER_SDK` / `COLLECTOR_SDK` | 页面加载的主签名脚本（扁平化 `for+switch` 小型 VM 群 + 异或常量字符串表）与独立环境指纹采集脚本 |
| `SIGNER_INST` | 页面主世界已初始化的签名器实例，调用同步出签入口返回签名串及参与签名的字段序说明 |
| `ALGO_SEED_KEY` | 缓存在 `localStorage` 中、按设备指纹键控的服务端下发算法描述块（决定派生票据属于服务端认可的在线族还是离线降级兜底族） |
| `ENV_SEG` | `MULTI_SIG` 中的环境载荷段：由缩进格式 `JSON.stringify(envObj, null, 2)` 经字节重排与自定义字母表编码生成 |

---

## 一句话结论

当同一份由页面真实生成的合法签名在页面内 `fetch` 返回 `200`、换到本地普通 HTTP 客户端或多种命名 TLS 指纹档位却全部返回 `403`（`0` 字节）时，切勿盲目推翻签名算法或穷举 TLS 档位——**TLS 指纹仿真库默认会注入档位自带的 `User-Agent` 版本串**，一旦与 `ENV_SEG` 环境载荷内嵌的 `User-Agent` 子串相差哪怕一个小版本号，网关就会按“请求头与签名内嵌身份不自洽”直接拒绝。强制固定发包 `User-Agent` 与出签环境读取的 UA 逐字符一致后，单变量即可将 `403` 翻转为 `200`。

---

## 技术指纹（候选线索）

### 1. 脚本与多段式令牌特征
- **双脚本协作**：`SIGNER_SDK`（`200 KB+`，函数级 `for(;;)+switch` 扁平化分发，各模块使用不同单字节异或密钥保护常量字符串表）负责组装多段式令牌并计算主摘要；独立的 `COLLECTOR_SDK` 在页面早期运行并将环境/行为摘要写入全局存储供主签名脚本读取。
- **自描述字段序与多段结构**：同步出签方法返回的对象除 `MULTI_SIG` 外还附带参与摘要拼接的字段顺序列表；令牌按分隔符拆开后，环境段长度约 `700~830` 字符（自定义 Base64 变体），票据段前缀区分“服务端算法块派生值”与“本地缺省降级值”。
- **伴生会话头映射**：请求查询串或请求头中的两个设备/会话标识字段分别与两条已有会话 Cookie 逐字相等。

### 2. 环境与调用纪律特征
- **原生性与自动化探测**：读取 `navigator.webdriver`、遗留自动化全局属性（通过 `'key' in window` 检测属性存在性）、`Function.prototype.toString` 格式、`document.all` undetectable 特性、`window.window === window`、宿主运行时全局对象（`process` / `Deno` / `Bun`）及 DOM 子节点数量。
- **未消费签名配额惩罚**：在真实页面连续调用同步出签入口十余次却不实际发出对应请求，会触发会话异常判定并使后续请求重定向至风控拦截页。

---

## 问题定位记录

```text
现象：本地发送业务请求一律返回 HTTP 403 + 0 字节；同一时刻将签名放到页面内 fetch 发送稳定返回 HTTP 200 与完整业务 JSON
失败层：传输与请求形态层（请求头 User-Agent 与签名环境段内嵌 UA 失配），而非主签名摘要算法或 Canvas/WebGL 渲染值
依据：
  1. 保留浏览器令牌其余全部段、仅替换本地复现的主摘要段 → 页面通道稳定返回 200（证明主摘要段计算正确）
  2. 取页面刚生成的合法令牌（耗时 <200ms）：走普通 Node HTTP 客户端 → 403；走 curl_cffi 切换 6 种 Firefox/Chrome/Safari TLS 档位（使用各档位默认请求头）→ 全部 403
  3. 固定 TLS 仿真档位，仅将请求头 User-Agent 显式覆写为与 ENV_SEG 内嵌 UA 子串完全一致的字符串 → 单变量翻转为 HTTP 200 且命中目标业务数据（S3）
路线：R3（jsdom 预置真实 DOM 节点计数、原生性补丁与 localStorage 算法描述块，先后加载 COLLECTOR_SDK 与 SIGNER_SDK 出签）+ TLS 仿真客户端（显式锁定同一套 UA 与会话 Cookie）
外部依赖声明：初始会话 Cookie、设备指纹标识与对应 localStorage 算法描述块均取自用户提供的合法授权浏览器会话，过期或触发频控时按链路 K 由合法会话更新，不在代码中硬编码凭据
结论强度：证明（双传输通道对照 + 单变量锁定 UA 自洽翻转 403→200；按段替换排除高熵图形摘要值强校验）
```

---

## 已验证定位路径

```text
步骤 1：抓包筛主接口 —— 从首屏 20+ 条并发请求中确认唯一返回目标列表实体的 FEED_EP（并记录全量字段名，避免单字母业务字段被按名过滤漏掉）
步骤 2：主世界探活实例 —— evaluate_js(..., world="main") 定位已初始化的 SIGNER_INST 及其同步出签入口，采集固定输入下的金标准样本
步骤 3：编码入口单点注入取明文（替代静态硬破自定义编码与全量插桩）——
        全量开启 rewrite_member_access 会干扰扁平化 VM 执行状态导致出签报错；
        改为在导航/刷新前通过 instrumentation(action="install", inject=[...]) 在自定义编码器入口单点插入 1 行探针，直接导出编码前的缩进 JSON 明文（ENV_SEG）
步骤 4：结合引擎级原生追踪与数量维度扰动定位未知整数字段 ——
        一方面启用 launch_browser(enable_trace=True) + trace_property_access 获取 77 个固定 Gecko 原生点中的实际命中项作为正向线索；
        另一方面对明文 JSON 中含义不明的整数字段做「数量扰动」：向 jsdom 的 document.head 追加 N 个 <meta>、向 document.body 追加 M 个 <div>，观察到对应槽位精确变化 +N 与 +M，锁定为 head.childElementCount 与 body.childElementCount
步骤 5：按段替换做服务端校验消融 ——
        固定有效基线逐项替换发现：Canvas/WebGL 摘要只要满足非空合法十六进制格式即可通过（服务端不核对具体设备像素哈希），而遗留自动化全局键、toString 原生格式、document.all 与真实 DOM 节点计数为必过项
步骤 6：双通道传输与请求头自洽对照（可用 replay_request(impersonate=...) 或 curl_cffi）——
        锁定 TLS 仿真客户端覆盖默认 User-Agent 导致的版本错配，显式固定 User-Agent 与签名环境完全一致后稳定到达 S3
```

---

## 还原代码骨架（R3 `jsdom` 出签 + 锁定 UA 的 TLS 传输）

```javascript
// 1) jsdom 环境关键补丁（在加载 COLLECTOR_SDK 与 SIGNER_SDK 之前执行）
// a. 计数型 DOM 探测位：使用真实 DOM 节点对齐基线数量级（伪造单属性 getter 无法通过树一致性交叉检查）
while (doc.head.childElementCount < targetProfile.headCount) {
  doc.head.appendChild(doc.createElement('meta'));
}
while (doc.body.childElementCount < targetProfile.bodyCount) {
  doc.body.appendChild(doc.createElement('div'));
}

// b. 遗留自动化标记清理：仅赋值 undefined 会导致 ('callPhantom' in win) 仍为 true，须彻底移除属性并断言
for (const flag of ['callPhantom', '_phantom', '__playwright__binding__']) {
  Reflect.deleteProperty(win, flag);
}

// c. 预置合法会话下发的指纹与算法描述块到 localStorage，使 SDK 自行派生在线族票据
//    （直接覆写实例表层缓存属性会被内部重派生逻辑绕过）
win.localStorage.setItem(FP_STORAGE_KEY, sessionFixture.fingerprint);
win.localStorage.setItem(ALGO_SEED_KEY, sessionFixture.algoDescriptor);
// 另有 Function.prototype.toString Firefox 多行原生格式与 document.all 补丁见 references/jsdom-env-patches.md
```

```python
# 2) Python TLS 仿真发送：显式传入与 jsdom 出签完全相同的 SESSION_UA，禁止被 impersonate 档位默认 UA 覆盖
from curl_cffi import requests as creq

headers = {
    "user-agent": SESSION_UA,  # 必须与签名环境段内嵌的 UA 逐字符一致
    "accept": "application/json, text/plain, */*",
    "origin": ORIGIN_URL,
    "referer": REFERER_URL,
    "cookie": SESSION_COOKIE_HEADER,
}
resp = creq.get(
    FEED_EP,
    params={**business_params, SIG_QUERY_KEY: multi_sig},
    headers=headers,
    impersonate=TLS_IMPERSONATE_PROFILE,  # 选用与目标运行环境大版本家族匹配的 TLS 仿真档位常量
    timeout=20,
)
assert resp.status_code == 200 and len(resp.content) > 0
payload = resp.json()
assert payload.get("code") == 0
```

---

## 假设与纠偏

| 当时的假设 | 推翻它的证据 | 纠偏后的结论 |
|---|---|---|
| “6 种 `curl_cffi` TLS 指纹档位全部返回 `403`，说明服务端识别了 `curl_cffi` 的底层 TLS 栈或 `ENV_SEG` 里的 `canvas`/`webgl` 不对” | 同一份签名保持不变，仅在 `curl_cffi` 请求头中显式锁死 `User-Agent` 与签名内嵌 UA 一致，立刻返回 `200` 与完整业务数据 | `impersonate` 档位默认会覆写自带版本的 `User-Agent`，导致请求头 UA 与签名内嵌 UA 版本不一致；做 `T1` 传输对照时必须显式钉死 `User-Agent` |
| “必须先把自定义字母表、块反转与字节重排算法完全逆出来，才能看懂 `ENV_SEG` 差在哪” | 在编码函数入口用 `instrumentation(inject=[...])` 插入 1 行转储代码，刷新一次直接拿到完整缩进 JSON 明文 | 目标是做环境读值差分而非复写编码器时，优先在编码前单点取明文，把二进制盲猜降维成 JSON 字段对比 |
| “直接给 `SIGNER_INST` 的表层票据属性赋值就能替换令牌里的票据段” | 表层赋值或挂简单属性拦截后，产出的第 4 段依旧落入服务端拒收的本地兜底前缀 | SDK 在出签时从 `localStorage` 算法描述块按指纹实时重新派生票据，必须按真实存储键预置输入源而非改表层派生产物 |
| “必须给 `jsdom` 接原生渲染后端算出和真机一模一样的 `canvas` / `webgl` 哈希” | 用按段替换实测本地生成的非空合法 32 位十六进制摘要，服务端完全放行达 S3 | 先用替换消融区分“服务端真校验位”与“仅需格式合法的高熵采集位”，不为免校验字段堆重依赖 |

---

## 踩坑记录

| # | 坑 | 现象 | 解决方法 |
|---|---|---|---|
| 1 | 任由 TLS 仿真档位使用内置默认 `User-Agent` | 档位默认浏览器小版本号与签名环境段里的 UA 不符，全档位 `403` | 发包显式传 `headers={"User-Agent": SESSION_UA}`，并用回读核对实际发出的头 |
| 2 | 在真实页面高频空转调用出签函数却不发包 | 连续生成约十余个未消费签名后会话被标记异常并跳风控页 | 遵循在线实验预算：即签即用，避免在产值会话中无节制空跑出签函数 |
| 3 | 在页面加载完成后才安装 `inject` 探针或函数 Hook | 采集脚本在首屏初始化期已执行完毕并缓存结果，探针日志为空 | 使用 `persistent=True` 或在 `navigate` / `reload` 之前先注册 `instrumentation(action="install")` 路由 |
| 4 | 提取异或字符串表时按裸字符做括号配对 | 解码调用的参数字符串字面量内本身含 `]` 或 `}`，导致深度计数提前归零只截出局部 | 词法扫描时先跳过引号/转义字符串字面量内部的括号再统计配对深度 |
| 5 | 把 `ENV_SEG` 明文当成紧凑 `JSON.stringify(obj)` 估算长度 | 明文与密文长度比例始终差约两百字节 | 实测编码前调用的是带缩进的 `JSON.stringify(obj, null, 2)`，以入口探针实抓明文为准 |
| 6 | 沙箱内采集脚本残留定时器导致 Node 进程不退出 | 单次出签或批跑结束后事件循环挂起 | 复用长驻沙箱实例按请求出签，销毁时显式调用 `dom.window.close()` 清理定时器 |
| 7 | 按 `name` / `title` 子串启发式过滤业务响应字段 | 目标实体的标题字段实际采用单字母键名，被过滤器直接漏掉 | 首采打印单条样本的完整顶层与列表项键集合，按实测 schema 取值 |

---

## 关键经验总结

1. **传输层 `impersonate` 对照必须锁死身份头自洽**：当签名载荷把 `navigator.userAgent`（或平台/客户端提示）编码进密文时，HTTP 层的 `User-Agent`、`sec-ch-ua*` 与签名沙箱的 `navigator` 构成强绑定对；切换 TLS 指纹档位时必须显式钉住原 `User-Agent`，否则测到的是“头与载荷自相矛盾”而非“TLS 不通”。
2. **扁平化 VMP 优先单点编码入口取明文 + 原生点正向定位**：全量 AST 成员改写容易触碰 VMP 执行栈或耗时阈值；结合 `trace_property_access`（77 个固定 Gecko 原生点正向线索，不改写 JS 源码，但注意其非全量覆盖且不能宣称完全不可检测）与编码器入口 1 行 `inject` 明文探针，兼顾稳定性与字段可读性。
3. **计数型环境字段用「真实 DOM 数量扰动」一步定语义**：对明文环境 JSON 里看似魔数的整数槽位，在沙箱中增减 `N` 个真实 DOM 节点或插件项即可线性反推其对应的集合属性，并自然满足多 API 间的树结构自洽校验。

---

## 可验证事实清单

- [x] 页面主签名脚本同步出签返回值自带参与签名的有序业务字段列表
- [x] 在编码器入口单点注入探针可直接捕获未编码的缩进格式环境 JSON 明文
- [x] 向 `document.head` 与 `document.body` 增减真实子节点会使环境 JSON 中两个计数槽位同步线性增减
- [x] 预置 `localStorage` 算法描述块后沙箱可稳定产出在线可验证票据族，无需伪造 GPU 级 `canvas`/`webgl` 像素哈希
- [x] 同一合法签名在 TLS 仿真通道下仅当请求头 `User-Agent` 与环境段内嵌 UA 逐字符一致时稳定返回 `200` 业务数据
