# Codex Mobile 架构

## 组件

- `host/` 使用 Go 1.24.4 和纯 Go SQLite 驱动 modernc.org/sqlite v1.45.0。入口 `main.go` 管理 HTTPS、认证、命令与 SSE。`state.go` 负责调度和持久化，`codex.go` 实现 Codex App Server 的 stdio 协议，`inbox.go` 提供可选的文件数据源。
- `ios/` 是 SwiftUI 应用，最低 iOS 17。本次使用 Xcode 27.1、Swift 6.4 编译器的 Swift 5 模式。XcodeGen 2.44.1 的定义和生成的 Xcode 工程一起提交。修改 project.yml 后在 ios 目录执行 `xcodegen generate`。App.swift 默认展示项目和紧凑会话列表，底部标签与左右滑动共用分页状态，统计页复用同一份索引，Conversation.swift 显示队列和任务，Client.swift 管理连接、重连和钥匙串，Pairing.swift 扫描二维码或接收粘贴内容。
- `server/` 是可选的内网 TCP 转发器。手机与 Mac 直接建立 TLS 1.3 会话。中继只转发字节，限制为私网地址和 64 个并发连接。两端已互通时无需部署中继。它不提供离线推送或 NAT 穿透。
- `scripts/` 放置构建、验签、配对、健康探测和模拟器测试工具，Swift 不引入外部依赖。终端 Codex CLI 实测版本 0.132.0，桌面内置程序实测 0.179.0-alpha.5.1，升级时应先执行本地协议测试。

## 生命周期

项目归属一个分组，本机注册绝对目录。手机只能选择已注册项目。一个移动会话绑定一个持久化 Codex thread ID。首次任务调用 thread/start，之后每次用 thread/resume 恢复原线程，收到一致的 ID 才发 turn/start。每个活动任务运行一个 app-server 进程，结束后关闭。桌面同步从本机读取已有 thread ID，恢复失败时保留原线程和错误信息。登录身份和原生上下文存放在同一 Mac 用户的 Codex 环境中，迁移时仅复制 state.json 不足以恢复上下文。

Codex 在任务执行期间按原生策略自动压缩。用户也可将 thread/compact/start 作为当前会话的队列项。监听 contextCompaction 完成事件，保存压缩次数。压缩可能丢失细节、产生用量。最近一轮 token 数由 thread/tokenUsage/updated 提供，不能据此推算精确剩余窗口。App 保存的历史文本与模型当前窗口独立。打开历史、网络重连、文件轮询、队列等待都不会启动模型。

同一会话始终串行。项目默认 serial，两个继承该策略的会话互斥。项目改为 parallel 后多个会话可同时运行。单会话 serial 表示独占整个项目，优先级最高。单会话 parallel 可以和继承串行的会话并行。已等待的独占任务阻止后来的任务插队。修改策略只影响新的调度，不中断已开始的任务。不同项目互不阻塞。并行任务使用同一项目目录，上下文相互独立，文件修改仍会相互影响。需要硬隔离时可把不同 Git worktree 注册成独立项目。

主机以用户身份启动 Codex，使用 workspace-write 和 never，不自动批准越权工具，未支持的交互请求返回错误。项目代码、工具配置以及本机的 Codex 插件必须可信。单任务最长两小时。停止操作用 turn/interrupt，引导用 turn/steer 加 expectedTurnId，服务端同时核对会话和正在运行的任务 ID，避免错误注入下一轮。引导失败后输入仍保留，可自行排队。

## 从桌面同步到手机

部署后的 Go 主机默认每 4 秒读取一次本机 Codex Desktop 的 SQLite 索引，手机连接、下拉刷新和任务结束也触发刷新。整个同步过程不发起模型请求。读取使用 mode=ro、query_only、短事务和忙等待超时，可见 WAL 内已提交的记录。同步程序不改桌面数据库，不访问认证文件。此适配器面向本机的数据库结构，桌面版本升级后若字段变化，保留原目录、提示用户并重试。当前按单人 Mac 用户目录管理，所有已配对设备具有相同的桌面历史访问权限。

- desktop.go 从 state_5.sqlite 的 projects、project_roots 和 threads 读取名称、目录、顺序和未归档的桌面用户会话。用 .codex-global-state.sqlite 的 settings 还原项目 ID 映射、置顶顺序、会话分配和未归组标记。保留移动端自建项目和调度设置。匹配已有目录时复用原项目，匹配原线程时去重。归档或删除会话后移出手机列表，有本机任务的记录留在主机供审计。
- 使用 thread_history_1.sqlite 的 thread_history_projection_state 和最新轮次状态判定更新。history.go 按 thread_turns 的顺序读取 thread_items，每页 20 轮，默认预热最近 4 个已结束会话的首页。只展示用户文字、助手可见消息、计划和简化的活动标记，图片显示占位，跳过系统信息、推理、原始工具输出和命令参数。单条用户文字最多 32,000 字符，助手消息最多 64,000 字符。桌面端仍保留原文。
- 索引缓存在主机 state.json。最近访问的页面放入内存 LRU，按序列化数据计量，最多 16 MiB 或 64 页。已结束会话单页不超过 4 MiB 时原子写入 desktop-pages 目录，权限 0600。启动和写入时清理超过 7 天或超出 96 MiB 的旧页。版本不匹配时重建。历史页与队列独立，按原始 turn ID 消除同一移动任务的两份记录。
- groups.go 将移动端分组名称列表 customGroups 和项目 ID 对应的分组选择 groupChoices 保存在主机 state.json 中。移动端每个项目只归属一个分组，同一主机上的设备共享设置，原始分组随来源更新。SSE 快照的 groups 包含可选分组，包括已经建好但暂时为空的分组。项目的 group 为当前展示值，覆盖时 sourceGroup 为来源值。分组、项目、会话一起参与增量索引比较。
- iOS 首屏只请求目录和状态，每项目默认展示 3 个会话，可展开或搜索。打开会话时才拉正文，载入更早内容每次扩大 20 轮，连接期间只推送变化的任务，切换会话时释放上一会话正文。使用临时 URLSession，不把消息存入本地数据库。手机连接断开后主机仍可独立更新。
- 归属明确且目录可用的空闲桌面会话可以提交新任务，使用桌面内置 Codex 的 thread/resume 和 excludeTurns。源数据的读取和主动续写分开，主动任务会由 Codex 自己写入原会话。桌面执行中的会话禁止从另一进程引导或打断，手机任务仍按原规则排队和引导。未分组、目录缺失、工作目录与项目不匹配的会话仅查看。两个独立进程没有分布式锁，同一会话或目录应避免在两端同时发起写任务。手机自建项目和分组不会反向写入桌面侧栏。

## 数据与网络

项目、会话、队列和可见输出保存在主机私有目录 state.json。单进程文件锁、互斥调度、写临时文件后同步并原子替换。关键状态立即落盘，流式输出约每秒写盘一次。重启时标记先前执行中的任务为中断，避免自动重复修改代码，等待中的任务继续调度。适用于单人工作区，历史长期积累会增加文件写入量。保留助手可见文本和进度，单个命令输出只保留最后约 16 KiB，不转发隐藏推理。完成时优先选择 final_answer，缺失时取最后一条可见助手消息，不单独调用模型总结。

私网 HTTPS，手机检查配对时固定的证书 SHA-256 和主机证书名 codex-mobile.local，禁用 HTTP 重定向。主机仅接受私网、回环来源。除 /health 之外要求 Bearer 凭据。每个配对设备具有同一组权限。Mac 上的配对文件和历史含敏感数据，限制在个人账户内。

- GET /health 返回构建提交。
- GET /v1/stream?chat=会话ID&limit=20 返回 SSE。首次含项目、会话和选中会话最近一页任务，后续传送顺序和有变化的任务，约 140 ms 合并一次。新客户端加 delta=1，若目录未变化，reuseIndex 为 true，沿用同一连接已收到的索引。历史窗口上限 500 轮。空闲 15 秒保活。断线重订阅时重建快照，iOS 在后台暂停订阅，Mac 上的任务继续运行。
- POST /v1/action 接收 JSON。操作 op 可为 new、createGroup、assignGroup、projectMode、mode、enqueue、up、cancel、steer、stop、compact。project / chat / job 为各实体 ID，text 是标题、分组名、模式或输入。createGroup 会新建分组并加入指定项目，分组名去除首尾空白后需为 1 至 32 个字符，不含控制字符，不能与已有名称重名。assignGroup 按名称选择已有分组，空字符串恢复来源分组。enqueue 和 compact 的 id 为客户端生成的幂等键。最多 128 KiB。不提供任意路径注册和远程 shell 接口。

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
