# Codex Mobile 架构

## 组件

- `host/` 使用 Go 1.24.4 标准库。入口 `main.go` 管理 HTTPS、认证、命令与 SSE。`state.go` 负责调度和持久化，`codex.go` 实现 Codex App Server 的 stdio 协议，`inbox.go` 提供可选的文件数据源。
- `ios/` 是 SwiftUI 应用，最低 iOS 17。本次使用 Xcode 27.1、Swift 6.4 编译器的 Swift 5 模式。XcodeGen 2.44.1 的定义和生成的 Xcode 工程一起提交。修改 project.yml 后在 ios 目录执行 `xcodegen generate`。App.swift 展示项目和会话，Conversation.swift 显示队列和任务，Client.swift 管理连接、重连和钥匙串，Pairing.swift 扫描二维码或接收粘贴内容。
- `server/` 是可选的内网 TCP 转发器。手机与 Mac 直接建立 TLS 1.3 会话。中继只转发字节，限制为私网地址和 64 个并发连接。两端已互通时无需部署中继。它不提供离线推送或 NAT 穿透。
- `scripts/` 放置构建、验签、配对、健康探测和模拟器测试工具，无额外 Go / Swift 库依赖。Codex CLI 实测版本 0.132.0，升级时应先执行本地协议测试。

## 生命周期

项目归属一个分组，本机注册绝对目录。手机只能选择已注册项目。一个移动会话绑定一个持久化 Codex thread ID。首次任务调用 thread/start，之后每次用 thread/resume 恢复原线程，收到一致的 ID 才发 turn/start。每个活动任务运行一个 app-server 进程，结束后关闭。不会导入官方客户端的会话列表，也不会在恢复失败时悄悄换新线程。登录身份和原生上下文存放在同一 Mac 用户的 Codex 环境中，迁移时仅复制 state.json 不足以恢复上下文。

Codex 在任务执行期间按原生策略自动压缩。用户也可将 thread/compact/start 作为当前会话的队列项。监听 contextCompaction 完成事件，保存压缩次数。压缩可能丢失细节、产生用量。最近一轮 token 数由 thread/tokenUsage/updated 提供，不能据此推算精确剩余窗口。App 保存的历史文本与模型当前窗口独立。打开历史、网络重连、文件轮询、队列等待都不会启动模型。

同一会话始终串行。项目默认 serial，两个继承该策略的会话互斥。项目改为 parallel 后多个会话可同时运行。单会话 serial 表示独占整个项目，优先级最高。单会话 parallel 可以和继承串行的会话并行。已等待的独占任务阻止后来的任务插队。修改策略只影响新的调度，不中断已开始的任务。不同项目互不阻塞。并行任务使用同一项目目录，上下文相互独立，文件修改仍会相互影响。需要硬隔离时可把不同 Git worktree 注册成独立项目。

主机以用户身份启动 Codex，使用 workspace-write 和 never，不自动批准越权工具，未支持的交互请求返回错误。项目代码、工具配置以及本机的 Codex 插件必须可信。单任务最长两小时。停止操作用 turn/interrupt，引导用 turn/steer 加 expectedTurnId，服务端同时核对会话和正在运行的任务 ID，避免错误注入下一轮。引导失败后输入仍保留，可自行排队。

## 数据与网络

项目、会话、队列和可见输出保存在主机私有目录 state.json。单进程文件锁、互斥调度、写临时文件后同步并原子替换。关键状态立即落盘，流式输出约每秒写盘一次。重启时标记先前执行中的任务为中断，避免自动重复修改代码，等待中的任务继续调度。适用于单人工作区，历史长期积累会增加文件写入量。保留助手可见文本和进度，单个命令输出只保留最后约 16 KiB，不转发隐藏推理。完成时优先选择 final_answer，缺失时取最后一条可见助手消息，不单独调用模型总结。

私网 HTTPS，手机检查配对时固定的证书 SHA-256 和主机证书名 codex-mobile.local，禁用 HTTP 重定向。主机仅接受私网、回环来源。除 /health 之外要求 Bearer 凭据。每个配对设备具有同一组权限。Mac 上的配对文件和历史含敏感数据，限制在个人账户内。

- GET /health 返回构建提交。
- GET /v1/stream?chat=会话ID&limit=20 返回 SSE。首次含项目、会话和选中会话最近一页任务，后续传送顺序和有变化的任务，约 140 ms 合并一次。空闲 15 秒保活。断线重订阅时重建快照，iOS 在后台暂停订阅，Mac 上的任务继续运行。
- POST /v1/action 接收 JSON。操作 op 可为 new、projectMode、mode、enqueue、up、cancel、steer、stop、compact。project / chat / job 为各实体 ID，text 是标题、模式或输入。enqueue 和 compact 的 id 为客户端生成的幂等键。最多 128 KiB。不提供任意路径注册和远程 shell 接口。

## 外部数据源

通过受信任的生产者调用上述 API，或在部署时设置 MOBILE_INBOX 指向主机私有目录。启用后每 5 秒按文件名读取一批 .json，仅执行入队操作。先以临时扩展名写入再改名。每个文件一个任务，示例如下。

```json
{"id":"issue-17-v2","chat":"从主机选择的会话ID","text":"复核登录模块的错误提示"}
```

可在 Mac 执行以下命令查看本机的会话 ID。

```bash
jq '.chats[]? | {id,title,project}' "$HOME/Library/Application Support/codex-mobile/state.json"
```

处理后文件追加唯一后缀及 .accepted 或 .rejected。结果回到对应移动会话。目录的写权限等同于提交研发任务的权限。未配置时不轮询。尚未绑定具体第三方数据源。
