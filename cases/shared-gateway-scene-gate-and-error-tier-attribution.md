# 共享多路复用网关按场景键分化的校验范围、多 VM 导出面辨识与业务错误码归层

> 难度：★★★★
> 还原方案：R0（免校验场景路由键）+ B: 沙箱执行 / E: jsdom 环境模拟（强校验场景路由键运行原始 SDK）
> 实现语言：Node.js / Python
> 最后验证日期：2026-12-17
> 平台类型：通用（已脱敏）
> 适用范围：统一多路复用 RPC 网关（同一接口路径、同一外层摘要协议与同一拦截 SDK，按请求载荷内 `sceneKey` 分流不同业务场景），配套 Camoufox MCP 1.14.1
> 到达层级：S2（离线生成载荷被服务端接受）+ S3（命中目标业务数据）+ S4 部分（多页连续分页与协议签名种子续期）
> 失效条件：网关收紧特定 `sceneKey` 的动态令牌策略、拦截器切换导出模块版本或外层会话Jar完整性策略调整

本案例的结论只对上述验证范围成立，不是跨站全局规则。

---

## 一句话结论

**同一网关路径、同一操作名、同一拦截 SDK 与同一套会话 Cookie 下，服务端校验策略仍可按业务载荷内的路由/场景键（`sceneKey`）剧烈分化**：本例中列表流场景 `SCENE_A` 对动态环境令牌 `REQ_TOKEN` 既不校验存在性也不校验内容（传固定占位串、随机同格式串或不传均稳定达 S3，真实前置条件是完整携带合法授权会话的 Cookie Jar）；而同接口下的检索建议场景 `SCENE_B` 则严格校验一次性 `REQ_TOKEN`。动手逆向前**按 `(接口路径, 操作名, sceneKey)` 粒度独立执行四组消融**，并用版本号/导出面快速区分同目录并存的多份 JSVMP 脚本，可直接省去对免签场景的整套补环境投入与报错脚本的无效脱壳。

---

## 技术指纹

### JS 与架构特征

- [x] 多业务共用单一 RPC 网关端点 `RPC_GATEWAY_EP`，外层查询串固定携带协议版本、应用标识、毫秒时间戳 `t`、公开摘要 `OUTER_DIGEST` 与序列化业务 JSON `payload`（内含分流键 `sceneKey`）
- [x] 动态风控参数不在业务层拼接，而由独立 XHR/fetch 拦截层 `INTERCEPTOR_SDK` 在发包前统一向 URL 或请求体追加 `REQ_TOKEN`、`SEED_TOKEN` 与 `ENV_ENVELOPE`
- [x] 同一静态资源目录下并存多份体积相近的单行扁平化状态机 JSVMP 脚本（逐请求出签脚本 `REQ_VM_SCRIPT`、同源 `iframe` 持久种子脚本 `SEED_VM_SCRIPT`、环境信封脚本 `ENV_VM_SCRIPT`），表面混淆形态高度相似
- [x] `ENV_VM_SCRIPT` 在内部捕获环境异常时会向诊断端点构造 `new Image().src` 错误打点 URL（查询参数携带具体缺失阶段编号），但在禁用真实外网资源加载的 `jsdom` 中，`Image.onload` 永不触发会导致签名导出函数静默不挂载且无报错

### 参数与凭证特征

- [x] `OUTER_DIGEST`：由短期协议签名种子 Cookie `SIGN_SEED_COOKIE` 的令牌前缀、时间戳 `t`、固定公开标识与最终发送的 `payload` 原文做标准哈希（32 位十六进制）计算；首次冷请求无种子时服务端返回短期令牌为空错误码并下发 `Set-Cookie: SIGN_SEED_COOKIE=...`
- [x] `REQ_TOKEN`：`<主版本号>!<Base64 密文>` 结构，**单次有效（用过即作废）**；带参数调用时将目标未签名请求 URL 写入内部配置参与编码。本地零交互沙箱产出的完整合法令牌比真实浏览页面（含自然交互缓冲记录）短约 20%～25%，但并非空种子的极短退化兜底串
- [x] `SEED_TOKEN`：`REQ_VM_SCRIPT` 的 `getSeedToken()` 方法本身并不执行加密运算，仅从 `localStorage[SEED_STORAGE_KEY]` 直读由同源 `iframe` 内 `SEED_VM_SCRIPT` 预先写入的缓存串；清空该存储键后立即返回空串
- [x] `ENV_ENVELOPE`：固定单字符前缀 + 无填充 Base64url 密文 + 末尾替代填充符（填充个数满足 `(3 - payloadBytes % 3) % 3`）
- [x] 会话 Cookie Jar（含服务端签发的会话/设备登记凭证 `DEV_CRED_COOKIE`）：前端只读不生成；同格式客户端随机伪造串必被拒，且仅裁剪保留 1～2 项核心 Cookie 时同样被拒，需保持同域完整 RFC 6265 Cookie Jar 一致性

### 响应分层特征

- [x] 统一返回 `HTTP 200` 包裹业务状态码，不同失败层返回不同错误码族：
  - `ERR_PARAM_OR_REPLAY`：动态参数格式/绑定不合法，或复用了已消费的一次性 `REQ_TOKEN`
  - `ERR_SIGN_TOKEN_ROTATED`：短期协议签名种子 `SIGN_SEED_COOKIE` 缺失或跨窗口轮换（响应同时下发新 `Set-Cookie`）
  - `ERR_RATE_COOLDOWN`：短窗口请求频率过高触发临时冷却提示
  - `ERR_CHALLENGE_OR_RESTRICTED`：会话凭证无效、缺失或触发验证/受限门禁（命中时按链路 K 立即停止当批）

---

## 问题定位记录

```
现象：同一网关 RPC_GATEWAY_EP 下，SCENE_A 在精简仅留单条 Cookie 时触发受限拒绝；
      SCENE_B 在携带完整授权会话但传固定占位 REQ_TOKEN 时返回 ERR_PARAM_OR_REPLAY。
失败层：
      - SCENE_A：会话/请求形态层（Cookie Jar 完整性与服务端已登记会话凭证），而非动态签名层
      - SCENE_B：动态值层（同会话同请求模板下，仅将占位串换为新鲜 REQ_TOKEN 即翻转至 S3）
路线：SCENE_A 走 R0（不运行重型 JSVMP）+ 完整授权会话 Jar；
      SCENE_B 走 R3（最小 jsdom 沙箱运行未修改的 REQ_VM_SCRIPT / ENV_VM_SCRIPT）
外部依赖：合法授权会话导出的同域完整 Cookie Jar（含 DEV_CRED_COOKIE）与一次存储种子缓存；
          短期 SIGN_SEED_COOKIE 由协议标准 Set-Cookie 自动续期
结论强度：
      证明 —— 当前版本 SCENE_A 对 REQ_TOKEN 不校验存在性与内容（真值 / 同长随机串 / 占位串 / 删键四组均达 S3）
      证明 —— 当前版本 SCENE_B 严格校验一次性 REQ_TOKEN（占位/随机/重放已用值均返 ERR_PARAM_OR_REPLAY，新鲜真值达 S3）
      支持 —— 该网关对会话 Cookie 存在多字段冗余或完整度阈值校验（N-1 单删某非主项不翻转，但激进裁剪至极小集即失败）
```

---

## 已验证定位路径（按当前目标核对后再用）

1. **浏览器取证与崩溃自愈保障**：`launch_browser()` + `network_capture(action="start", capture_body=True)` 导航至目标页（若长时分析中偶发内容进程标签页崩溃，`MCP v1.14.1` 再调 `launch_browser()` 会通过 `healed_page=True` 在当前上下文原地补建标签页并保留已抓包缓冲与 Cookie，无需销毁重来）。
2. **多 JSVMP 脚本快速归属辨识（免盲目脱壳）**：
   - 在页面主世界（`evaluate_js(..., world="main")`）枚举拦截器模块挂载对象，读取候选实例的 `getVersion()`（或版本元数据字段）与 `Object.getOwnPropertyNames(inst)`；
   - 将实例返回的版本号与抓包中 `REQ_TOKEN` 的明文前缀 `<主版本号>!` 直接比对，一步确认真实生产者为 `REQ_VM_SCRIPT`，排除同目录下无出签导出方法的 `SEED_VM_SCRIPT`；
   - 在独立观察会话中临时移除 `localStorage[SEED_STORAGE_KEY]` 再调 `getSeedToken()`，观察到立返空串，确认该参数为存储直读种子而非逐请求计算值。
3. **按 `(网关路径, 操作名, sceneKey)` 执行四组参数消融**：
   - 固定完整授权会话 Cookie Jar，分别对 `SCENE_A` 与 `SCENE_B` 测试 `REQ_TOKEN` 的「新鲜真值 / 同长同字符集随机值 / 静态占位值 / 删除该参数」；
   - 确认 `SCENE_A` 四组全部稳定返回目标业务数据（S3），直接归入 `R0`；仅对 `SCENE_B` 进入 `R3` 补环境。
4. **本地拦截 SDK 自带诊断信标 + 破除 `Image.onload` 静默挂起**：
   - 本地 `jsdom` 保持外网隔离，同时在 `Image.prototype.src` 的 setter 中本地记录诊断打点 URL 参数（不发真实网络请求），按 SDK 自报的缺失项逐个补齐 `window.matchMedia`、`HTMLAnchorElement` 与基础 `<head>`/`<body>` 节点；
   - 为离线 `Image` 桩补上 `setTimeout(..., 0)` 异步触发 `onload`，并轮询导出函数就绪状态，消除 `ENV_VM_SCRIPT` 不报错却永不挂载签名函数的静默卡死。
5. **端到端 S3 验收与错误码分层处置**：以目标业务记录字段断言 S3，不拿“离线密文字节长度与交互后页面完全相等”当验收门槛。

---

## 还原代码模板（通用骨架）

```javascript
// 1) 外层公开摘要：确保对最终实际发送的同一份序列化 payload 字符串计算哈希
const crypto = require('node:crypto');
const md5Hex = (s) => crypto.createHash('md5').update(s, 'utf8').digest('hex');

function buildRpcQuery({ signSeedCookie, appFlag, apiName, apiVer, payloadJson }) {
  const seed = (signSeedCookie || '').split('_')[0] || '';
  const ts = String(Date.now());
  const digest = seed ? md5Hex(`${seed}&${ts}&${appFlag}&${payloadJson}`) : '';
  return { t: ts, appFlag, sign: digest, api: apiName, v: apiVer, payload: payloadJson };
}
```

```javascript
// 2) R3 离线沙箱关键桩：截获本地诊断信标 + 异步触发 Image.onload 防初始化静默挂起
function installOfflineImageAndMediaStubs(win, diagnosticLog = []) {
  win.Image = class OfflineImage extends win.EventTarget {
    constructor() {
      super();
      this._src = '';
    }
    set src(val) {
      this._src = String(val);
      // 仅在本地记录 SDK 自带错误打点参数，绝不发起外网请求
      diagnosticLog.push(this._src);
      setTimeout(() => {
        if (typeof this.onload === 'function') this.onload(new win.Event('load'));
      }, 0);
    }
    get src() {
      return this._src;
    }
  };

  if (typeof win.matchMedia !== 'function') {
    win.matchMedia = (query) => ({
      matches: false,
      media: String(query),
      addListener() {},
      removeListener() {},
      addEventListener() {},
      removeEventListener() {},
      dispatchEvent() { return false; },
    });
  }
}
```

---

## 假设与纠偏

| 当时的假设 | 推翻它的证据 | 纠偏后的结论 |
|---|---|---|
| “同目录下文件名与业务最像的 `SEED_VM_SCRIPT` 就是 `REQ_TOKEN` 的生成脚本，直接开始逆向它” | `SEED_VM_SCRIPT` 的 `getVersion()` 与 `REQ_TOKEN` 的明文版本前缀对不上且导出面无出签函数；`REQ_VM_SCRIPT` 的版本号与前缀完全一致 | 同目录并存多份混淆 VM 时，先用主世界导出键枚举 + 版本号比对明文前缀锁定真实生产者，再决定是否加载或分析 |
| “既然网关接入了动态风控拦截器，该接口下所有 `sceneKey` 都得跑通全套 JSVMP 才能拿数据” | `SCENE_A` 在四组消融（真值 / 随机值 / 占位值 / 删键）下全部达 S3，仅 `SCENE_B` 拒绝假值 | 多路复用网关常按内部 `sceneKey` 配置差异化校验策略，消融实验须绑定 `(接口, 操作名, sceneKey)` 分别验证 |
| “每次单删 1 条非主 Cookie（`N-1` 消融）都能成功，说明只保留最后 1～2 条核心 Cookie 组成最小集也一定能过” | 仅保留 1～2 条 Cookie 时立刻被网关拒绝，而保持同域完整 Cookie Jar 稳定达 S3 | 存在冗余伴生 Cookie 对（$C_1 \lor C_2$）或整包完整度评分时，`N-1` 单项可删推不出 `1-of-N` 极小集可行；默认按 RFC 6265 同域作用域整包携带 |
| “本地沙箱产出的 `REQ_TOKEN` 比真实浏览页面短约 20%，说明环境没补齐、服务端一定拒收” | 核对结构确认并非未初始化的极短退化串（仅少了页面历史交互事件缓冲），提交 `SCENE_B` 稳定达 S3 | S1 需拦截空种子极短退化兜底串，但对结构完整的零交互载荷应以在线 S3 业务命中为准，不必强追与长驻交互页的字节长度一致 |
| “请求一旦返回非成功业务码就说明会话凭证已失效” | 区分错误码后发现 `ERR_SIGN_TOKEN_ROTATED` 伴随新 `Set-Cookie: SIGN_SEED_COOKIE`，吸纳新种子重算一次外层摘要即恢复 S3 | 先按业务错误码归层：短期签名种子轮换走协议内 `Set-Cookie` 刷新；参数/重放错误换算新一次性令牌；遇 `ERR_CHALLENGE_OR_RESTRICTED` 则按链路 K 立即停止当批，交回授权用户会话恢复，绝不靠轮换身份硬撞 |

---

## 关键经验总结

1. **多路复用网关的消融粒度必须下沉到路由/场景键**：同一 URL 与操作名背后可能挂载数十个业务场景，四组存在性/真伪性消融只耗费 4 次受控请求，必须在具体 `sceneKey` 上先回答“要不要算”。
2. **多 VM 并存先查导出面、版本号前缀与存储直读关系**：30 秒的主世界对象探测与存储键清空对照，能把“一次性存储种子”与“逐请求签名 VM”彻底分开。
3. **善用离线截获的 SDK 自诊断打点，同时提防 `Image.onload` 静默挂起**：外网隔离的 `jsdom` 中，给 `Image.prototype.src` 挂本地收集器并异步回调 `onload`，既能白盒读出 SDK 自己上报的环境缺口，又能避免异步挂载流程无声卡死。
4. **避免 `N-1` 单删 Cookie 导出“极小集”的逻辑谬误**：冗余字段或完整度阈值会让单删每项都看似无害、合删却触发阻断；除非经成组折半验证过子集，否则保持同域完整授权会话 Cookie Jar。
5. **严守业务错误码分层与链路 K 停批纪律**：把短期协议签名种子轮换（`Set-Cookie` 续期）、一次性令牌重放报错、短窗频控冷却与受限/验证响应严格区分——前者按协议刷新重算，后者立即停批并汇报外部会话依赖。

---

## 可验证事实清单

- [ ] 主世界目标出签实例的版本元数据返回值与抓包中 `REQ_TOKEN` 的 `<主版本号>!` 前缀一致
- [ ] 在独立观察会话中清空 `SEED_STORAGE_KEY` 后，`getSeedToken()` 返回空字符串
- [ ] `SCENE_A` 在固定授权会话 Jar 下的四组 `REQ_TOKEN` 消融（真值 / 同长随机 / 占位 / 删键）均通过目标数据字段 S3 断言
- [ ] `SCENE_B` 复用已成功消费过的同一枚 `REQ_TOKEN` 重放时稳定返回 `ERR_PARAM_OR_REPLAY`，换新算未使用值即恢复 S3
- [ ] `OUTER_DIGEST` 的摘要原文与最终实际发出的 `payload` 字符串逐字节一致（含内层序列化转义）
- [ ] 离线 `jsdom` 沙箱执行全过程零外网请求发出，且 `ENV_VM_SCRIPT` 导出函数在事件循环下一拍后稳定变为 `function`
