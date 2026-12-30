# 运行与发布

## 开发机

在 Apple Silicon Mac 上使用 Go 1.24.4、Xcode 27.1、Python 3.9+、OpenSSL、Node 和已登录的 Codex CLI。用 `codex login status` 确认。脚本均以自身路径为根目录，环境变量通过 export 或命令前缀传入，见 .env.example。不会隐式加载环境文件。

- `./dev.sh check` 检查格式、脚本语法、go vet、竞态、单元测试、TLS 中继、真实 Codex 程序对本地 Responses 测试接口的恢复、引导和压缩，最后编译模拟器应用。安装桌面版时，TestMobileDesktopRoundTrip 在隔离的 CODEX_HOME 下经 HTTP 创建会话，验证重复提交、首轮 SSE 增量、临时命名请求和标题回写，再用独立的桌面 App Server 进程验证项目列表、标题、跨端续写、重启、归档和恢复。不使用线上模型。
- `./dev.sh` 启动签名开发主机和 iOS 模拟器。回环端口 DEV_PORT 默认 18764，状态在 .local/dev。发送任务会调用真实模型并有权修改本项目。Ctrl+C 停止主机。
- `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui` 在隔离目录和回环端口 18763、18762 上使用 Python 测试替身跑 XCUITest。外观测试会切换深浅色并重启应用，截图存入测试报告，结束时恢复为跟随系统。用 `xcrun simctl list devices available` 查找 UDID。开发和测试会更换所选模拟器的配对，重新运行部署可切回正式主机。
- 直接开发 Swift 可打开 ios/CodexMobile.xcodeproj。修改工程定义后在 ios 下运行 `xcodegen generate`。脚本的模拟器目标为 arm64。
- 主屏幕使用 `ios/Sources/Assets.xcassets/AppIcon.appiconset/Icon.png`（1024 × 1024、不透明）。更新应用内图标时，在仓库根目录运行 `xcrun swift scripts/icon.swift 透明狗头.png`，传入至少 256 × 256 像素的正方形透明图，提交生成的 `ios/Sources/Shared.xcassets/Dog.imageset/Dog.png`。主应用和分享扩展共用这张 256 × 256 的图片。

## 构建与身份

运行 `./build.sh`，成功后原子发布产物目录 dist。RELEASE、COMMIT 和 SHA256SUMS 记录 1.75.1、提交和各文件校验值。dirty 标识的构建不可部署。macos-arm64/host、iphoneos/CodexMobile.app、iphonesimulator/CodexMobile.app 以及 linux-amd64/relay 和 linux-arm64/relay 可分开发送给受信任的设备。iOS 为开发签名，要求设备在对应有效开发描述文件中。未进行 App Store 发布或公证。

1.75.1（iOS 构建号 100）修复图片放大后向下拉无法退出的问题。执行 `IOS_DEVICE_ID=<真机UDID> ./deploy.sh ios` 覆盖更新，保留配对，无需更新 Mac 主机或中继。回滚到 1.75 后，放大到超出屏幕高度时需先缩小或轻点退出。

`./dev.sh check` 验证越界回弹和手指速度方向。使用 `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui -only-testing:MobileUITests/Flow/testZoomedPhotoPull -only-testing:MobileUITests/Flow/testPhotoPreview` 在隔离模拟器上检查放大、上下滚动、慢拉后回弹、同一次快速下拉越过顶部退出及横图适高后的下拉退出。

1.75（iOS 构建号 99）增加黑底全屏图片预览。执行 `IOS_DEVICE_ID=<真机UDID> ./deploy.sh ios` 覆盖安装主应用和扩展，沿用现有配对、Mac 主机与中继。回滚到 1.74 会恢复原有图片查看方式。

`./dev.sh check` 中的 photo-check.swift 验证尺寸、双击定位与下滑判定。在隔离模拟器上运行 `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui -only-testing:MobileUITests/Flow/testPhotoPreview -only-testing:MobileUITests/Flow/testPhotoExportAndShare -only-testing:MobileUITests/Flow/testReceivedFiles -only-testing:MobileUITests/Flow/testShareBatches`，检查小图、横图、长图、手势、保存和分享面板、缓存及草稿。测试会向模拟器相册写入样例，文件选择器位于「我的 iPhone」时还会导出测试图片。真机可用已有会话核对捏合、双击适高、顶部下滑与短拉回弹。

1.74（iOS 构建号 98）接入 Apple 推送通知。空闲时执行 `./deploy.sh host` 更新 Mac，再用 `IOS_DEVICE_ID=<真机UDID> ./deploy.sh ios` 更新 iPhone，不用更新中继。主机尚未配置发送密钥时，仍可使用原有本地通知。回滚到 1.73 前在手机关闭 Apple 推送并确认主机已退订，避免旧手机同时发本地通知。

### APNs 开发环境

1. 本项目沿用开发证书、团队 `4KWT6HL672` 和应用标识 `cc.raoqu.codex-mobile`。仅主应用需推送能力。首次配置在 Xcode 同步开发描述文件，保留原钥匙串和共享组。构建脚本核验主应用签名和描述文件的 `aps-environment` 均为 `development`。本版本只连接 Apple 沙盒，无需上架。个人副本按 INIT.md 安装，继续使用本地通知。
2. 由团队授权人员在 [Apple Developer 的 Keys 页面](https://developer.apple.com/account/resources/authkeys/list) 选择或创建该应用专用的 Sandbox APNs 密钥。核对团队、环境、Topic 和 Key ID。下载后妥善保管原文件，避免重复建钥或撤销其他应用的密钥。参见 [Apple 密钥管理说明](https://developer.apple.com/help/account/keys/create-a-private-key/)。
3. 每台负责发送推送的 Mac 在 `~/Library/Application Support/codex-mobile/apns` 下保留唯一一份 `AuthKey_<10位KeyID>.p8`。目录权限 0700，文件权限 0600，均使用普通路径，不使用符号链接。不要提交到 Git、放入项目输出目录、拷贝到手机或中继。主机在登记和发送时重新读取配置。网络须允许到 `api.sandbox.push.apple.com:443` 的 HTTP/2 连接。协议参见 [Apple 推送请求](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)。
4. 打开已配对的主应用，允许通知。在「设置」→「任务完成通知」开启「使用 Apple 推送通知」，确认当前主机为「已订阅 APNs」。点「发送测试通知」，核对「APNs 已接收测试通知」和手机的「APNs 测试通知」横幅。仅收到普通「测试通知」表示使用本地通道。主机在密钥缺失或不可读取时不启用订阅。切换主机可逐台检查。已配对开发 Mac 可用 `--verify-apns` 启动，读取应用容器的 `Library/Caches/codex-apns-check.json` 核对时间、是否获得设备令牌、主机数与订阅状态，回执不含令牌内容。
5. `./dev.sh check` 中的 TestPush 系列仅用临时密钥及隔离的 HTTP/2 服务验证签名、鉴权、去重、队列、重启续发与设备失效。模拟器验证本地通道和共用跳转。真机收到 APNs 通知需另行确认。私钥更新后回到应用前台重新登记。新密钥未验证前不要撤销旧密钥。

### 之前的版本

1.73（iOS 构建号 97）更新任务完成通知。使用 `./deploy.sh ios` 覆盖安装，沿用配对、Mac 主机和中继。升级后打开一次应用，连接原主机核对任务。旧版正在显示的系统后台进度可能在安装时中断，新版不再创建这项进度。系统暂停接收或安装中断后，等下次成功连接补报。回滚到 1.72.2 会恢复原来的后台进度和逐会话提醒，旧版无法读取新版尚未发出的汇总。

「设置」→「任务完成通知」默认开启「队列全部结束后合并通知」。核对锁屏标题预览、单项点击打开会话、多项显示成功任务数且打开队列内的「本次完成」。`./dev.sh check` 覆盖旧版记录迁移、同会话多项成功、失败与取消、打断恢复、点击目标和去重。隔离模拟器运行 `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui -only-testing:MobileUITests/Flow/testTaskCompletionNotification -only-testing:MobileUITests/Flow/testMergedCompletionNotification`，分别检查后台单项通知、合并开关、队列未清空时不提醒、应用退出后重连补报和两个点击入口。系统是否唤醒应用及真实覆盖安装期间的提醒需在 iPhone 另行核对。

1.72.2（iOS 构建号 96）让控制中心新会话在项目核对前即可输入和添加附件。用 `./deploy.sh ios` 覆盖更新，沿用现有配对、控件、Mac 主机和中继。无需重新添加按钮。回滚到 1.72.1 后，跨主机新建会重新等待目录。

`./dev.sh check` 验证目标选择、缓存不匹配、项目移除、只读和索引异常。在隔离模拟器上运行 `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui -only-testing:MobileUITests/Flow/testSlowControlDraft`，测试用主应用内的模拟按钮触发控制中心路由，延迟第二台回环主机的连接 5 秒，检查固定项目预览、提前输入、发送禁用和联网后草稿保留。系统按钮按下文 testSessionControls 验证。

1.72.1（iOS 构建号 95）让同一条消息的图片和文件按顺序横排，宽度不足时自动换行。用 `./deploy.sh ios` 覆盖更新，重开历史会话即可生效，沿用现有配对、Mac 主机和中继。隔离模拟器上的 `Flow/testAttachmentFlow` 检查图文附件混排、换行和文件预览，`Flow/testDesktopHistory` 检查会话及回放中的双图并排，`WorkflowTests/testTemplateFlow` 复查任务模板的居中换行和点选。

1.72（iOS 构建号 94）在控制中心直接提供 1 号和 2 号主机的新会话按钮。用 `./deploy.sh ios` 覆盖更新主应用和两个扩展，保留配对，无需升级 Mac 或中继。打开一次「二狗子」，在「我的主机」核对编号。控制中心点「＋」→「添加控制」，搜索「二狗子」，分别添加两个按钮。升级前已固定的按钮仍指向原主机，未固定的按钮默认打开 1 号。回滚至 1.71 会失去独立的 2 号入口，并恢复选机弹窗。

`./dev.sh check` 检查独立控件标识、旧版入口、同名主机、编号稳定性、失效标识和项目选择。在 iOS 18 及以上的独立模拟器上将两个默认按钮添加到控制中心首页。用 `SIMULATOR_ID=<模拟器UDID> ./dev.sh ui -only-testing:MobileUITests/Flow/testSessionControls` 检查两个按钮能否分别直达 Studio、Notebook 隔离主机的新会话。未添加按钮时此测试会跳过。空白输入框、已发送的会话和同主机新建无需确认。输入草稿后点另一台主机，检查「取消」保留内容、「清空并切换」只打开目标草稿，返回不创建任务。勿使用真实主机测试发送。

1.71（iOS 构建号 93）增加控制中心「AI 新会话」。使用 `./deploy.sh ios` 覆盖安装，保留配对和分享设置，无需升级 Mac 或中继。安装后打开一次「二狗子」同步主机。iOS 18 及以上可在控制中心多次添加该控件，点编辑中的按钮选主机，放宽显示名称。回滚到 1.70 将失去该入口。

`./dev.sh check` 检查同名主机、顺序、改名、移除、编号复用和项目选择。用独立模拟器和 `./dev.sh ui` 的两台测试主机，验证两个按钮各自绑定 Studio、Notebook，切换后编号不变，冷启动、前台和后台均打开对应的新会话。检查返回不创建任务、切换确认可取消、移除配对后旧按钮无法跳转。勿使用真实主机测试发送。

1.70（iOS 构建号 92）将分享发送移至主应用的会话页。轻点「创建会话」或快捷功能自动发送，左右滑动只填入草稿。用 `./deploy.sh ios` 覆盖安装主应用和分享扩展，无需更新主机或中继。回滚到 1.69 会恢复扩展内发送，旧版无法接收尚未打开的批次。

主应用和 Share 均需 App Groups 的 `group.cc.raoqu.codex-mobile.sharing` 容器。首次签发时用相同团队在 Xcode 中启用并同步两个目标的开发描述文件，保留现有钥匙串组和证书。检查两份签名和描述文件中的 `com.apple.security.application-groups` 包含同一组。个人工程按 INIT.md 使用个人标识对应的独立容器。

隔离模拟器中执行 Flow 的 testShareDefaultTap、testHostShareTemplates、testHostSharing、testShareLink、testShareExtension、testShareBatches、testMarkdownBatch 和 testMarkdownFile。检查两类入口的轻点和横滑、跨主机选择、附件顺序和取消。用慢速隔离主机确认主应用气泡中的上传进度和回执，主应用退出后从外部测试应用分享，核对冷启动、草稿和一次性接收。

1.69（iOS 构建号 91）恢复系统分享先预览、再选「创建会话」或快捷功能的流程。直发和手动发送都在新会话里显示连接与上传进度。用 `./deploy.sh ios` 覆盖安装主应用和分享扩展，保留配对、默认项目、快捷功能及缓存设置，无需升级 Mac 或中继。回滚至 1.68 会重新直达默认草稿。

用隔离模拟器的 `Flow/testHostShareTemplates` 检查首屏无输入栏、菜单顺序、横滑编辑、返回和轻点直发。用 `testHostSharing`、`testShareLink`、`testShareBatches`、`testShareExtension` 检查单主机和多主机选择、网址、多图、文件及取消。慢速线路下核对轻点快捷功能后键盘保持收起，连接和上传期间项目、正文与附件持续可见，Mac 确认后才打开已创建的会话。

1.68（iOS 构建号 90）增加系统后台刷新检测、默认静默接收、按会话缓存原件和视频保存到相册。用 `./deploy.sh ios` 覆盖安装主应用和扩展，保留配对，无需升级 Mac 主机或中继。回滚 1.67.1 会恢复原来的手动缓存和图片保存行为。用 `./dev.sh check` 验证最近完成 20 个和最近点开 10 个会话的范围、去重及淘汰。隔离模拟器的 testBackgroundCache、testSilentCacheAndVideo 和 testReceivedFiles 分别检查后台完成与未读、预取与视频入相册、原有预览和导出。测试会向模拟器相册写入样例。

真机打开「设置」→「后台接收与缓存」检查静默开关及系统状态。已配对的开发 Mac 也可用 devicectl 携带 `--verify-background` 参数启动主应用，再从应用容器取回 `Library/Caches/codex-background-check.json`，核对本次时间戳、系统状态、应用开关和当前可用性。回执不含配对或消息信息。允许刷新不保证唤醒时间。可在通知关闭时验证后台接收，低电量模式或系统禁用时核对状态提示，恢复前台后检查补齐情况。

1.67.1（iOS 构建号 89）在接收分享后的默认草稿中直接显示「快捷功能」及各自的主机和项目。用 `./deploy.sh ios` 覆盖安装主应用和分享扩展，保留配对、默认项目和快捷功能，无需更新 Mac 或中继。回滚后可从左上角「分享选项」使用快捷功能。隔离模拟器的 `Flow/testHostShareTemplates` 检查首屏顺序、横滑编辑、链接直发、改动文字或附件后的确认及返回保留草稿。用 `testHostSharing`、`testShareLink`、`testShareBatches` 和 `testShareExtension` 复查无快捷功能时的默认草稿、切换主机、预览和取消。

1.67（iOS 构建号 88）增加 iPhone 任务完成本地通知。用 `./deploy.sh ios` 覆盖安装，沿用配对、主机与中继。真机首次发送任务成功后按系统提示允许通知，也可在「设置」→「任务完成通知」中开启、测试或前往系统通知设置。检查横幅、声音、锁定屏幕和专注模式。没有 APNs 依赖，系统结束后台接收后需要重新连接才能补报。回滚旧版会停止发送通知。`./dev.sh check` 验证去重与重连。使用隔离模拟器运行 `Flow/testTaskCompletionNotification` 检查权限、前台测试横幅、后台任务完成通知及点击返回，`Flow/testSessionCompletion` 检查已读行为。

1.66（iOS 构建号 87）为导入、上传、下载和缩略图增加进度条，系统分享直接打开默认草稿。用 `./deploy.sh ios` 覆盖安装主应用与扩展，保留配对、默认项目和快捷功能，无需升级 Mac 主机或中继。回滚旧版会恢复先选入口的流程。`./dev.sh check` 验证单项和多项进度、未知长度以及上限。隔离模拟器用 testShareLink、testShareExtension、testHostSharing、testHostShareTemplates、testShareBatches、testMarkdownBatch、testMarkdownFile 和 testReceivedFiles 检查直接进入、切换、取消、发送、预览和缓存。慢速线路下另检查传输字节、百分比随进度增加，上传后等主机确认才打开会话。

1.65（iOS 构建号 86）将多阶段模板直接列在项目内和新会话候选中，支持左滑修改、复制和删除。普通与多阶段任务各有独立的空闲定时设置。等队列空闲后在服务外运行 `./deploy.sh host`，用 `./deploy.sh ios` 覆盖安装手机端，无需升级中继。旧主机不提供定时普通任务。升级保留历史计划、旧定时设置和已有项目模板。回滚旧主机前先关闭定时普通任务并在服务外备份状态。旧客户端无法管理定时普通任务，回滚手机前也请先关闭。用 TestScheduledTask、TestReviewSchedule、template-check.swift 及隔离模拟器 WorkflowTests 验证。

1.64（iOS 构建号 85）支持从「历史计划」和「待我处理」左滑取消并永久清除计划。队列清空后从服务外执行 `./deploy.sh host`，用 `./deploy.sh ios` 覆盖安装客户端，无需更新中继。旧主机不显示取消入口。升级保留原有计划，回滚不会恢复主动清除的记录。`TestCancelPlan` 系列验证版本、调度、原生轮次中断、目录增量及重启。隔离模拟器的 `WorkflowTests/testCancelPlan` 验证两处手势、保留、清除和再次体检。

1.63（iOS 构建号 84）移除模板行尾的「修改」链接，支持按项目移除常用预设，从全局多阶段配置添加预设和全局模板。用 `./deploy.sh ios` 覆盖安装，保留已有模板、计划、定期体检副本和配对，无需升级 Mac 或中继。`./dev.sh check` 验证旧项目、预设开关、默认项与主机隔离。隔离模拟器的 `WorkflowTests/testReviewMembership` 和 `testTemplateRowEditing` 验证两种体检的选项、全局添加、项目移除、点击和左滑编辑。

1.62.1（iOS 构建号 83）增加「交互优化建议」多阶段预设。用 `./deploy.sh ios` 覆盖安装，保留项目默认、已有模板和计划，无需更新 Mac 主机或中继。`./dev.sh check` 检查预设 ID、各阶段内容及项目隔离。隔离模拟器的 `WorkflowTests/testInteractionPreset` 和 `testReviewPresets` 检查临时选择、应用到项目、逐项采纳、预览切换、取消及批准原生 Goal。

1.62（iOS 构建号 82）在「设置」增加「多阶段配置」，支持两个常用预设、另存副本和按项目预选体检模板。用 `./deploy.sh ios` 覆盖安装，保留原模板、定期设置与配对。沿用 1.60 起的项目计划接口，无需升级 Mac 或中继。用 `./dev.sh check` 检查旧数据、项目与主机隔离，模拟器 `WorkflowTests/testReviewPresets` 与 `testFeaturePresetCopy` 检查两个预设及副本、重启后预选、临时改选、人工采纳与设计审批、取消和确认执行。测试使用隔离主机和模拟回执。

1.61.4（iOS 构建号 81）将「新会话」中的任务模板按钮改为横向排列、自动换行。用 `./deploy.sh ios` 覆盖安装，沿用模板和配对，无需更新 Mac 主机或中继。隔离模拟器上的 `WorkflowTests/testTemplateFlow` 检查按钮排列、换行和点选填入草稿。

1.61.3（iOS 构建号 80）移除「接收分享」中的快捷指令入口和「用附件创建会话」动作。原「提示模板」更名为「快捷功能」，沿用原有分享配置。用 `./deploy.sh ios` 覆盖安装主应用与分享扩展，无需更新 Mac 主机或中继。核对「接收分享」只显示「默认项目」和「快捷功能」，系统分享菜单仍可创建会话或使用已有快捷功能。

1.61.2（iOS 构建号 79）在模板管理列表中增加「修改」入口，左滑也可修改预置模板。`./dev.sh check` 检查修改后的名称、提示词和项目启用状态。用 `./deploy.sh ios` 覆盖安装，保留已有模板和配对，无需更新 Mac 主机或中继。

1.61.1（iOS 构建号 78）在「新会话」中显示当前项目全部可用的普通任务模板，空间不足时可上下滚动。用 `./deploy.sh ios` 覆盖安装，沿用已有模板和配对，无需更新 Mac 主机或中继。

1.61（iOS 构建号 77）支持按项目增减全局任务模板、创建项目专属模板，普通任务和多阶段模板分别配置。用 `./deploy.sh ios` 覆盖安装，保留已有模板、配对和定期体检。无需更新 Mac 主机或中继。`./dev.sh check` 中的 template-check.swift 验证默认选择、项目与主机隔离及旧数据兼容。隔离模拟器的 WorkflowTests 检查项目模板、草稿追加、项目体检与定期体检。

1.60.2（iOS 构建号 76）为「项目体检」和「定期体检」增加问号按钮，提供配置说明、项目模板和多阶段模板示例。运行 `./deploy.sh ios` 覆盖安装，保留配对和原有体检设置，无需更新主机或中继。隔离模拟器的 WorkflowTests/testPlanHelp 检查两种入口、示例切换和返回后的草稿。

1.60.1（iOS 构建号 75）支持在「设置」中修改助手显示名称，分享预览和草稿顶部的图标增加歪头动效。执行 `./deploy.sh ios` 覆盖安装，保留配对，无需更新主机或中继。模拟器 testAssistantDisplayName 检查编辑、取消、重启和恢复默认名称，testShareLink 覆盖分享预览和草稿。检查动效时确认「减弱动态效果」开启后图标保持静止。

1.60（构建号 74）加入多阶段模板和定期体检，修复桌面版只读体检启动参数。用 ./deploy.sh host 与 ./deploy.sh ios 升级两端。定期体检默认关闭，由 Mac 在运行时调度。回滚前关闭定期体检并在服务外备份状态。TestReviewSchedule 用模拟时间覆盖休眠、停用和历史兼容，WorkflowTests 验证手机端设置。无需升级中继。

1.59（构建号 73）加入项目决策去重和增量体检。用 ./deploy.sh host 和 ./deploy.sh ios 升级。旧计划会保留，首次获取基线需要完整体检。TestIncrementalScan 使用临时 Git 仓库，TestInstalledGoalContinuation 使用隔离的本地响应服务核对原生续轮。

1.58（构建号 72）增加原生 Goal 逐项执行。用 ./deploy.sh ios 与 ./deploy.sh host 更新两端。独立 CLI 需要支持实验性 goals，桌面项目使用内置 CLI。目标受阻先核对原会话。若更新当前 Mac 服务，等待任务退出和队列清空后，按固定签名和路径从服务外部署，核验 commit 与健康后再确认交付。TestGoalTurns、TestGoalSequence 和 WorkflowTests 使用模拟协议，不会执行真实功能。

1.57（构建号 71）增加项目计划中的设计、讨论和审批。用 ./deploy.sh ios 和 ./deploy.sh host 更新两端，主机升级前先等待分析结束。TestDesignReview 验证批次、版本、失效和依赖。无需更新中继。

1.56（构建号 70）新增只读项目体检和提案待办。运行 ./deploy.sh ios 和 ./deploy.sh host 更新手机与 Mac，无需升级中继。等待所有分析及队列清空再切换主机。回滚到不认识计划的旧版前在服务外备份主机私有状态，以防旧版保存时丢弃未知字段。TestProjectPlan 和 WorkflowTests 使用合成数据。

1.55（构建号 69）新增普通任务模板。只需更新 iOS，执行 ./deploy.sh ios 并检查版本。隔离模拟器可用 SIMULATOR_ID=<设备ID> ./dev.sh ui -only-testing:MobileUITests/WorkflowTests 验证模板草稿。

1.54（构建号 68）在助手回复中直接展示 visualize 交互图表。先用 `./deploy.sh ios` 覆盖安装，再等运行、排队和引导确认中的任务清空后从服务外执行 `./deploy.sh host`。按下文检查固定路径、签名、提交和 TLS 服务。无需更新中继或重新配对。主机升级后，原文件仍在可访问目录时，重开旧会话或点「重试」即可加载图表。

`./dev.sh check` 中 TestVisualizationFiles、TestDesktopVisualization 和 scripts/markdown-check.swift 验证历史与实时引用、分段消息、路径、文件类型、大小限制和代码示例。模拟器 testVisualization 用隔离项目检查正文和回放、选项卡、宽屏与适应屏幕切换、放大后的交互和返回时的选择状态。

1.53.1（iOS 构建号 67）在会话内的「任务队列」增加左滑「修改」，保留排队位置和附件。用 `./deploy.sh ios` 覆盖安装。保存修改需要 1.53 或更新版本的 Mac 主机，旧主机按下节升级，无需更新中继。模拟器 testQueueAndHistory 检查取消、保存、顺序和修改后的引导记录，testQueueManager 复查跨会话管理。

1.53（构建号 66）新增「会话」→「排队任务」标题右侧的管理入口，支持跨会话拖拽、左滑修改和删除。需要同步升级 iOS 和 Mac 主机，保留现有配对和中继。可先用 `./deploy.sh ios` 覆盖安装手机端。旧主机仍可从各会话管理队列。等执行中、排队和引导确认中的任务清空后，在服务外执行 `./deploy.sh host`，按下文复核固定路径、签名、提交和 TLS 健康状态。

`./dev.sh check` 中 TestQueueStreamAndEdit、TestQueueSchedulingAfterMove 和 Swift 检查覆盖排队订阅、过期变更、附件保留、跨会话排序、串行、并行和独占。模拟器 testQueueManager 在两个忙碌会话中检查入口、调度标记、跨会话拖动、修改正文、重开顺序和逐条删除。

1.52（iOS 构建号 65）精简会话内的任务队列。长按整行上下拖动排序，左滑使用「引导」「排序」「删除」。用 `./deploy.sh ios` 覆盖安装，保留配对，无需更新主机或中继。

`./dev.sh check` 验证跨行排序、边界和失效操作。模拟器 testTaskNavigation 检查行距、长按拖动、左滑移至队尾、重开面板后的顺序和逐条删除。testQueueAndHistory 检查左滑引导、删除和历史记录。

1.51（iOS 构建号 64）将分享菜单改为单行，先列「创建会话」，再列模板。轻点模板直接发送，横滑先编辑。发送成功后尝试打开对应主机的新会话。用 `./deploy.sh ios` 同步覆盖主应用与分享扩展，保留配对、默认项目和模板，无需更新主机或中继。

模拟器 testHostShareTemplates 覆盖列表、左右滑动、链接和混合附件直发，testHostSharing、testShareLink 和 testShareExtension 检查手动发送、取消和会话跳转。真机可从 Safari 或「照片」分享，分别在主应用处于后台和已退出时验证。若系统未自动打开，30 分钟内手动进入应用可接续最近一次已确认的会话。

1.50.2（iOS 构建号 63）将「二狗子」署名旁的时间统一为 `MM.dd HH:mm`，例如 `12.26 15:47`。用 `./deploy.sh ios` 覆盖安装即可，保留配对，无需更新主机或中继。模拟器 testDesktopHistory 和 testMobileDesktopFirstMessage 检查历史和实时回复的时间格式。

1.50.1（iOS 构建号 62）将会话回复署名统一为「二狗子」，应用内狗头改用透明背景，主屏幕图标不变。用 `./deploy.sh ios` 覆盖安装即可，保留配对，无需更新主机或中继。模拟器 testDesktopHistory 和 testMobileDesktopFirstMessage 检查旧会话和新回复的署名，testShareLink 检查分享预览和草稿标题。

1.50（iOS 构建号 61）分享网页链接或纯文本网址时，和附件共用预览与模板菜单。只有一个「创建会话」入口时也先显示菜单。用 `./deploy.sh ios` 更新主应用和分享扩展，沿用原有配对、模板与默认项目，无需更新主机或中继。

模拟器 testHostShareTemplates 检查链接和附件的模板顺序、跨主机选择非默认项目，以及编辑后发出的网址和提示词。testHostSharing 检查关闭一台主机的分享后仍可预览链接并选择剩余入口。testShareLink 检查网页链接和纯文本网址通过「创建会话」进入草稿、追加说明、发送和取消。

1.49（iOS 构建号 60）将主屏幕和系统分享菜单中的名称改为「二狗子」，图标换成斜吐舌头的卡通狗头。执行 `./deploy.sh ios` 即可覆盖安装，沿用应用标识、钥匙串、配对和分享设置，无需更新主机或中继。旧版 Mac 配对提示中的 Codex Mobile 指手机上的「二狗子」。

在主屏幕核对图标和名称，从系统分享菜单打开「二狗子」，检查预览和草稿的标题只显示同一图标。模拟器 testMarkdownFile、testShareBatches、testShareExtension 和 testShareLink 覆盖文档、图片和链接入口。

1.48（iOS 构建号 59，Mac 保持 1.47.3 构建号 58）在「设置」→「接收分享」增加「提示模板」。用 `./deploy.sh ios` 同步升级主应用和分享扩展，保留配对与默认项目，无需更新主机或中继。模板只保存在当前设备。旧版客户端不识别含模板的分享设置，如需回滚到旧版，先另存提示词并删除模板，恢复旧版分享目标格式。

模拟器 testHostShareTemplates 用两台隔离主机检查新增、编辑、拖拽排序、重启后菜单顺序、跨主机选择非默认项目、照片与文件一同发送和删除。testHostSharing、testShareLink 和 testDefaultProject 检查原有多主机、链接和默认项目流程。

1.47.3（Mac 构建号 58，iOS 保持 1.47.1 构建号 56）将旧中继发布目标移至仓库外，新增分发检查、朋友安装包与无历史源码包。无需更新远程中继。开发机执行 `./dev.sh check`，提交后执行 `./build.sh` 与 `./deploy.sh`。

1.47.2（Mac 构建号 57，iOS 保持 1.47.1 构建号 56）增加交互式安装指南和本机命令行配置。签名 Mac 包附带 `scripts/pair-device.sh`。个人工程安装与配对无需维护者的设备签名。维护者的发布流程和服务器协议不变，无需更新在用中继。

1.47.1（构建号 56）修复 Mac 菜单栏弹窗越过屏幕上沿的问题，Mac 与 iPhone 都提示扫码会自动添加已启用的中继。菜单测试检查正常和受限屏幕尺寸，识别渲染后的配对码，并验证停用中继后新码仅含直连。配对协议兼容旧版，无需更新中继服务。更新 Mac 后核对菜单栏底部版本，确认二维码、标题和关闭按钮均可见。

1.47 增加 Mac 菜单栏和可独立分发的出站中继。iOS 沿用 1.46.1（构建号 54）和原配对协议。已有中继不需要更新。开发机执行 `./dev.sh check`，提交后执行 `./build.sh` 和 `./deploy.sh`。新增检查使用临时身份验证二维码解码、切换与关闭线路、导出文件范围、摘要、并发反向隧道和 TLS 数据传输。

1.46.1（iOS 构建号 54）将「收藏」和「取消收藏」移到项目「⋮」菜单，已收藏的项目在名称后显示小星标。用 `./deploy.sh ios` 更新客户端，保留已有收藏、配对、主机和中继。模拟器 testProjectFavorites 检查菜单操作、列表标记和重启恢复，testHostSwitch 检查主机切换，testPinnedProjectGroups 检查同一项目在两个分组中的标记同步。

1.46（iOS 构建号 53）在手机上缓存最近查看的 10 个原件。用 `./deploy.sh ios` 更新客户端，沿用配对、主机和中继。打开已缓存的文件时，点右上角刷新按钮可重新下载 Mac 上的版本。`./dev.sh check` 中的 scripts/file-cache-check.swift 验证 LRU 顺序、缩略图不提升顺序、重启、主机隔离与清理。模拟器 testReceivedFiles 检查重启后打开缓存图片、IPA 和文本，以及手动刷新。

1.45（iOS 构建号 52）将用户指令中的 Markdown 网页链接显示为可点击的文字。用 `./deploy.sh ios` 更新客户端，保留配对、主机和中继。重新打开已有会话即可查看。`./dev.sh check` 检查链接目标、正文保留和代码示例，模拟器 testPromptLinks 检查发送原文以及会话和回放中的链接。

1.44（iOS 构建号 51）让桌面置顶项目在加入手机分组后继续显示在「置顶项目」。用 `./deploy.sh ios` 更新客户端，沿用已有主机、配对和中继。升级后同步目录即可恢复此前已分组的置顶项目，无需重新分组。`./dev.sh check` 检查分组顺序、收藏去重和旧版选择。模拟器 testPinnedProjectGroups 通过隔离的桌面索引验证加入已有组、新建组、重启、项目分布、桌面取消置顶和恢复默认分组。

1.43（iOS 构建号 50）在系统分享列表中为每台启用分享且有可写默认项目的主机显示「创建会话」，副标题为「主机名 · 项目名」。用 `./deploy.sh ios` 更新客户端与内嵌分享扩展，沿用配对、主机和中继。升级后打开一次主应用，联网时自动补齐其他主机的分享目标。模拟器 testHostSharing 用两台隔离主机验证列表顺序、链接草稿和跨主机发送附件。testHostSwitch、testShareExtension 和 testShareLink 覆盖切换、移除及单主机流程。

1.42（iOS 构建号 49）在项目栏加入收藏星标，项目组菜单首项「收藏」可跨组查看常用项目。用 `./deploy.sh ios` 更新客户端，沿用配对、主机和中继。模拟器 testProjectFavorites 检查星标位置、跨组收藏、搜索、重启和取消收藏。testHostSwitch 检查切换主机后的收藏与筛选。testGroupOrder、testGroupSearch 和 testTabsAndGroups 复查原有分组行为。

1.41（iOS 构建号 48）支持从系统分享菜单直接将网页链接填入新会话，网址后留一个空格供继续输入。用 `./deploy.sh ios` 更新客户端和内嵌分享扩展，沿用配对、主机和中继。模拟器 testShareLink 检查链接和纯文本网址、自动聚焦、追加说明、发送和取消。testShareExtension、testShareBatches 和 testMarkdownBatch 复查附件预览与发送流程。

1.40（iOS 构建号 47）移除会话页顶部标题，支持在原行高内切换项目名显示，点行尾箭头可在同一项目新建会话。用 `./deploy.sh ios` 更新客户端，沿用已有配对、主机和中继。模拟器 testSessionListMode 检查项目名切换和重启记忆，testTaskNavigation 检查三组行高、独立菜单、草稿返回和原会话导航，testSessionCompletion 检查从已完成会话新建、发送和返回后的已读状态。

1.39（iOS 构建号 46）支持从会话、系统分享和附件草稿预览 Markdown 文件。用 `./deploy.sh ios` 更新客户端和内嵌分享扩展，沿用现有配对、主机和中继。重开之前的文件链接即可查看。

`./dev.sh check` 中的 scripts/markdown-check.swift 检查扩展名、标题、表格、章节链接和代码。模拟器 testMarkdownFile 从合成会话打开中文文档，验证宽表、章节跳转、系统分享及草稿预览。testMarkdownBatch 检查多文档分享时的预览和附件顺序。testMarkdown、testReceivedFiles 和 testShareBatches 覆盖消息排版、普通文件导出及图片混合分享。

1.38.1（iOS 构建号 45）修复重开长会话时历史回复叠在最新进度上的问题。用 `./deploy.sh ios` 单独更新客户端，沿用配对、主机和中继。模拟器 testTranscriptEntry 用带目录代码块的长回复和多组命令进度检查首次进入、缓存重开、上翻与回到最新。testTranscriptCompletion 检查任务结束和弹出键盘后的定位。

1.38（iOS 构建号 44）修复桌面会话占用后重复排队，增加「在分支中继续」。可先用 `./deploy.sh ios` 更新客户端，保留配对。等 Mac 任务和队列清空后从服务外执行 `./deploy.sh host`，核对固定路径、签名、提交和 TLS 健康检查。旧主机只支持原会话重试，更新后已有的未发送消息也可使用分支。无需更新中继。

`./dev.sh check` 的 TestRetry、TestWriterConflict 和 TestMobileDesktopRoundTrip 检查多个失败记录、并发重试、附件、旧客户端和桌面持锁期间的原生分支与上下文。模拟器 testRetryInBranch 和 testRetryUnsent 检查取消确认、原会话与分支重发、返回分支和草稿保留。

1.37.1（iOS 构建号 43）移除「任务队列」的「完成」按钮，缩小标题与首条任务以及各条任务之间的间距。用 `./deploy.sh ios` 更新客户端，保留现有配对。模拟器 testTaskNavigation 检查队列间距及下滑关闭后重新打开的任务顺序，testQueueAndHistory 检查引导、取消和清空后下滑关闭。

1.37（iOS 构建号 42）将连续的文件变更收为一个「文件变更」入口，展开后按完整路径去重。用下文的 `./deploy.sh ios` 更新客户端即可，沿用现有主机、配对和中继。已有会话中的文件变更也按此方式显示。

`./dev.sh check` 中的 scripts/history-check.swift 验证文件变更分组、同名文件、去重顺序和回放进度。模拟器 testFileChanges 检查实时追加、收起、全过程和回放，testRunningCommands 和 testToolGroups 复查相邻命令及工具的展开方式。

1.36（iOS 构建号 41）为会话被占用且主机明确提示尚未发送的消息增加「重试」。使用下文的 `./deploy.sh ios` 单独更新手机，沿用现有主机、配对和中继。重新打开已有会话也能重试。带附件的消息需要主机仍能提供原件，会产生重新下载和上传的流量。

`./dev.sh check` 的 TestWriterConflict 和 scripts/history-check.swift 覆盖自动重试、手动重试条件、去重和送达不明确的情况。模拟器 testRetryUnsent 使用本地替身模拟恢复会话时被拒绝，验证排队、重开会话、原文重发、草稿保留和重复消息消除。

1.35（iOS 构建号 40）将自动归档改为每台 Mac 一条统一规则。更新 Mac 主机和 iOS，沿用配对和中继。队列清空后按下文部署，复核签名、固定启动路径、提交和 TLS 探测。仅升级手机时会提示升级主机，旧手机无法更改全局规则。

在「设置」→「自动归档」中设置一次，所有现有和以后新增的项目都会分别保留指定数量的最近会话。默认关闭，预设每个项目 20 个。保存时会预览预计归档的项目数和会话总数。恢复旧会话前可先关闭自动归档或调高统一保留数，再在桌面 Codex App 中取消归档。1.34 的单项目规则不会转换成全局设置，升级时会清除旧规则。回滚到 1.34 后需重新配置。

`./dev.sh check` 的 TestAutoArchive 系列检查默认值、旧规则升级、多个项目及新项目独立计数、重启、活动顺序、保护条件及失败重试。TestMobileDesktopRoundTrip 在隔离目录中用独立的桌面 App Server 验证自动归档和恢复。scripts/history-check.swift 检查多项目预览和目录复用。模拟器 testAutoArchive 验证从设置直接进入统一规则、默认 20、输入校验、确认与取消、保留最新会话和关闭规则。

1.34（iOS 构建号 39）首次支持按项目分别配置自动归档，1.35 起改用统一规则。

1.33.1（iOS 构建号 38）在主机确认「引导」或「排队」成功后清空会话输入框和已提交的附件，失败时保留草稿。使用 `./deploy.sh ios` 单独更新客户端。

1.33（iOS 构建号 37）在项目、会话和设置页支持双指左滑循环切换已配对主机，保留当前标签。使用 `./deploy.sh ios` 更新客户端，保留配对，无需更换主机或中继。

模拟器 CycleHostTests/testCycle 用两台测试主机检查三个标签页的双指切换、主机名提示、右上角标识和单指翻页。双指轨迹由 Xcode 的 XCTest 测试运行器内部接口合成，仅编入模拟器测试目标。testHostSwitch 和 testTabsAndGroups 检查手动选择、分组和翻页。

1.32（iOS 构建号 36）在「设置」中显示当前主机的 Codex 周剩余额度和重置时间。同步升级 Mac 主机和 iOS，保留已有配对，无需更新中继。Mac 的 Codex CLI 需登录提供周额度的账号。连接旧主机、未返回周额度或首次查询尚未成功时显示「周额度暂不可用」。主机每小时刷新，失败后每 2 分钟重试。可检查安装目录下的 `weekly-quota.json` 和 host.log。无需另装 codex_usage 或配置定时任务。

`./dev.sh check` 中的 TestWeeklyQuota、TestQuotaRefresh 和 scripts/history-check.swift 检查周周期识别、缓存、重试、增量同步与倒计时。模拟器 testAppearance 和 testHostSwitch 用合成数据检查双进度条、展开时间、0% 和主机隔离。

1.31.1（iOS 构建号 35）修复浏览器活动标记直接显示在回复中的问题。用 `./deploy.sh ios` 单独升级客户端，重开已有会话即可，无需重跑任务、重新配对或更新主机和中继。scripts/markdown-check.swift 检查标题、分段接收和代码示例，模拟器 testBrowserActivity 验证实时显示、切换总结与全过程及回放。

1.31（iOS 构建号 34）将交互回复卡片移出实时消息滚动区，按调用次数折叠连续工具。用 `./deploy.sh ios` 单独更新客户端，沿用配对、主机和中继。模拟器 testReplyWhileStreaming 检查键盘弹出后持续追加消息时的输入框位置和回复内容，testToolGroups 检查全过程和回放的分组与逐条展开。

1.30（iOS 构建号 33）同时更新 Mac 主机和 iOS。仅升级 iOS 无法让 1.28 之前的主机提供 Codex 文件引用。部署后可直接重开历史消息，无需重跑原任务或更新中继。新版主机将「下载」「文稿」「桌面」的目录访问等待与 Codex 启动分开计时。手机提示等待时，请在 Mac 上核对 host 的访问请求。允许后任务继续，点「停止」可取消等待。文件接收失败时授权后点「重试」。

升级时登录服务改为运行安装根目录下的实际文件 `host`。旧版的 `current/host` 经符号链接解析后每次升级都对应不同路径。首次切换或回滚到旧版本时 macOS 可能再次询问权限。若曾拒绝，可在「系统设置」→「隐私与安全性」→「文件与文件夹」中检查 host 的对应目录。部署脚本不修改系统隐私授权。

`./dev.sh check` 中 TestFolderAccess、TestFolderConsentBeforeStartup 覆盖等待、拒绝、停止和授权后只提交一次，TestDesktopPDFCitation 检查旧桌面消息、中文路径和权限错误。模拟器 testInlineCitations 使用合成 PDF 检查下载、预览和导出入口。

1.29（iOS 构建号 32）重开时恢复上次选择的主机和项目组，切回其他主机时也恢复该主机的筛选。升级后沿用已保存的主机，项目组从首次选择起记忆。只需用 `./deploy.sh ios` 更新客户端，无需重新配对或更新主机和中继。模拟器 testHostSwitch 检查两台主机的筛选、重启和改回「全部」，testTabsAndGroups 检查空组的恢复。

1.28.1（iOS 构建号 31）修复桌面图片附件的文件路径和英文说明混入请求正文的问题。用 `./deploy.sh ios` 更新客户端，重开已有会话即可，无需重发、重新配对或更新主机和中继。

`./dev.sh check` 中的 scripts/markdown-check.swift 检查多图、混合附件、缺失图片、异常标记和正文保留。模拟器 testDesktopHistory 使用两张合成图片检查会话和回放，testInlineCitations 检查普通文件标签和引用。

1.28（iOS 构建号 30）识别 Codex 文件引用、桌面提问中的附件模板和简单公式上下标。先用 `./deploy.sh ios` 更新客户端，重开旧会话即可查看排版。等任务和队列清空后用 `./deploy.sh host` 更新 Mac，文件引用的预览和下载需要主机同步升级。无需迁移历史、重新配对或更新中继。

`./dev.sh check` 中的 TestFileCitations 覆盖文件授权和拒绝场景，scripts/markdown-check.swift 覆盖路径转义、表格内引用、代码示例、行内公式和不完整模板。模拟器 testInlineCitations 使用合成的桌面历史验证文件名、请求正文、下载预览和回放。

1.27（iOS 构建号 29）支持交互式选择和文字回复。请先更新 iOS，再在队列清空后更新 Mac 主机。原配对和中继保持不变。新版手机连接旧主机也能对符合格式的文字选择题快捷回复。原生工具问答需要两端升级后启动新任务，旧手机无法提交原生答案。更换主机版本前应等所有待回复任务完成或由用户停止。

`./dev.sh check` 中的 TestInputProtocol 在临时目录内用本地 Responses 测试接口检查两版 Codex 的原生提问和结果回传。TestInputValidation 检查失效、越权、漏答和重复题目。模拟器 testInteractiveReply、testAsyncReply 和 testLetterReply 验证多题改选、自由输入、重进会话、执行中引导和已完成文字题的下一轮回复。

1.26（iOS 构建号 28）修复助手回复中的 Markdown 标题、列表和表格显示为原始标记的问题。可按下文用 `./deploy.sh ios` 单独升级客户端，保留配对和原有主机、中继。重新打开历史会话即可查看新排版，无需重发任务。

`./dev.sh check` 中的 scripts/markdown-check.swift 检查中文标题、连续表格、空单元格、转义竖线、嵌套列表、代码和含空格的附件路径。模拟器 testMarkdown 用本地测试替身验证流式输出和总结、标题层级、表格换行及横向滚动。testDesktopHistory、testReceivedFiles 和两项 testTranscript 测试覆盖回放、附件和长会话。

1.25（iOS 构建号 27）修复长会话打开、缓存重进或长任务切换为总结时可能出现的整屏空白和跳动。主机协议、配对和中继均沿用原配置。

模拟器测试 testTranscriptEntry 用 25 轮长短交错的桌面历史验证首次打开、向上翻阅、回到最新和缓存重进。testTranscriptCompletion 用本地替身依次生成长段输出和较短总结，检查完成后、重新打开及弹出键盘时最后一行在屏幕内。

1.24（iOS 构建号 26）支持标准分享和快捷指令并存。自 1.61.3 起只保留标准分享入口。Share.appex 继续单独验签。

模拟器的 testShareExtension 覆盖单图、视频、文件、取消与发送。testShareBatches 在系统分享面板验证多图和混合文件。

1.23（iOS 构建号 25）把「项目分布」移到「会话」末尾，默认折叠，展开后仍可长按排序。第三个标签改为「设置」，点「默认项目」在浮层中选择。默认使用「自动选择最近项目」，保留已有固定项目或关闭分享的选择。沿用主机配对、协议和中继。

模拟器测试 testAppearance、testGroupOrder、testTabsAndGroups 验证标签切换、折叠、拖动和重启后的排序。testDefaultProject 检查小列表、取消与恢复自动选择，testHostSwitch 使用有 11 个可写项目的隔离主机检查搜索与选择。testShareExtension 验证固定项目后的系统分享。

1.22（iOS 构建号 24）给「当前任务」「排队任务」「最近完成」标题加上会话数，最近完成只计未读。空分组隐藏，仅有已读会话时保留最近 10 条入口并省略计数。沿用原有目录协议、配对和中继。

模拟器测试 testAppearance、testHostSwitch 检查空分组和仅有已读记录的情况。testTaskNavigation 检查同一会话排队两条消息时标题计为 1，清空队列后分组消失。testSessionCompletion 检查混合已读与未读的计数、全部已读和重启。

1.21（iOS 构建号 23）在全过程和回放中折叠连续命令，支持展开列表和单条详情。「最近完成」首次同步时排除既有桌面历史的未读提示，有未读时提供「全部已读」。请同时升级 Mac 主机和 iOS，沿用配对，无需更新中继。旧主机对桌面命令只提供合并过的活动标记，升级后会按需重建历史页。

`./dev.sh check` 通过 TestCommandUpdates、TestDesktopSync、TestMobileDesktopRoundTrip 和 scripts/history-check.swift 检查命令状态、完成来源、旧版阅读记录迁移和批量已读。模拟器测试 testRunningCommands、testDesktopHistory、testAppearance、testSessionCompletion 覆盖实时命令、回放、两层展开、首次同步和全部已读后重启。

1.20（iOS 构建号 22）将系统分享入口与主应用的新会话页合并。选择 Codex Mobile 后自动带入附件并聚焦输入框，点发送箭头一次即可。沿用已有配对和固定项目，无需快捷指令或更新中继。没有固定项目时，主应用同步项目列表后自动提供当前 Mac 最近打开的可写项目，未打开过项目则使用第一个可写项目。设置中可以固定项目或关闭分享。

`./dev.sh check` 检查自动选择、固定、关闭和失效项目。模拟器运行 `./dev.sh ui`，testShareExtension 通过系统分享面板验证免设置、自动聚焦、移除与恢复附件、取消、重启后固定项目以及单次发送。testAttachmentMenu、testMobileDesktopFirstMessage 和 testQueueAndHistory 验证主应用输入框、首条消息和会话排队。

1.19（iOS 构建号 21）新增第二个标签「会话」，包含统计卡片、当前任务、按会话汇总的排队任务和最近完成。项目分布和分享设置仍在「统计」。请升级 iOS 和提供完成记录的 Mac 主机，沿用已有配对和中继。旧主机可继续显示执行和排队状态，缺少最近完成所需的轮次标识。1.19 和 1.20 默认给未在本设备读过的所有结果显示绿点。

`./dev.sh check` 通过 TestDesktopSync、TestMobileDesktopRoundTrip、TestQueue 和 scripts/history-check.swift 检查跨端完成轮次、重启、未读、已读淘汰和主机隔离。`./dev.sh ui` 的 testAppearance、testTabsAndGroups、testSessionCompletion、testTaskNavigation 检查三个标签、重启后的已读状态、队列计数及各入口返回行为。

1.18（iOS 构建号 20）在手机内存中缓存最近查看的 30 个会话，点有输出的任务旁的播放按钮可回放缓存。升级这台 Mac 和 iOS 后，重开、翻页和断线重连可按版本补齐记录，进行中的输出可只传新增片段。旧主机仍能使用本地缓存与回放，重订阅时返回完整首帧。无需重新配对或更新中继。

`./dev.sh check` 中的 TestStreamResume、TestStreamAppend 和 scripts/history-check.swift 覆盖增量与回退、LRU 淘汰、分页和归档清理。模拟器运行 `./dev.sh ui`，testDesktopHistory 检查回放、暂停和恢复，testQueueAndHistory 检查正在执行的任务重开后继续追加，testTaskNavigation 检查跨入口重开。

1.17（iOS 构建号 19）更新 Mac 主机和 iOS。主机升级后，原有手机可直接重开历史会话，读取项目指定目录内的截图和已打包的真机应用。旧的 `dist/iphoneos/名称.app` 链接下载当前同名 `.ipa`。构建脚本将已签名的真机包封装为 `dist/iphoneos/CodexMobile.ipa`，解包复核主应用和分享扩展的签名，并将 IPA 纳入发布校验清单。下载到「文件」仅保存副本。真机优先直装，网络不可达时见[限时远程安装](#限时远程安装)。无需更改配对或重新部署中继。

主机对原线程恢复时的写入冲突进行有限重试。新版手机可在桌面任务执行时排队并取消，旧版手机仍需等待桌面任务结束后输入。用 TestWriterConflict 验证排队、并行、取消和防止重复提交，用 TestProjectDeliverables、TestTunnel 及模拟器的 testReceivedFiles、testTaskNavigation 检查截图、安装包、WSS 传输及桌面忙碌时的排队行为。公网中继可用 `"$D/current/host" probe "$(jq -r .relay "$D/pair.json")" "$(cat "$D/current/COMMIT")"` 复核，D 为下文 Mac 安装根目录。

1.16（iOS 构建号 18）包含系统分享扩展，主机沿用 1.14 起的附件协议，无需重新配对或更新中继。安装后在「统计」→「…」→「设置」选择默认项目。从其他应用分享文件到 Codex Mobile 时先检查项目名和附件，再发送。模拟器 UI 测试通过系统分享面板调用内嵌扩展，使用隔离的桌面项目和本地测试替身。

1.15.1（iOS 构建号 17）修复从「统计」的「当前任务」进入会话后返回到其他会话的问题。修复仅需升级 iOS，主机协议、配对和中继均不变。模拟器用 testTaskNavigation 在两条任务同时执行时验证标题、正文、返回按钮、侧滑返回和项目页入口。

1.15（iOS 构建号 16）需同时更新 iOS 和提供文件的 Mac 主机，复用已有配对和中继。旧主机无法提供下载。升级后打开已有会话即可加载图片，无需重发或重新执行任务。主机对文件的读取受 Mac 目录权限限制。手机只在点「保存到相册」时请求添加照片权限。无需为下载功能调整任务沙箱。

`./dev.sh check` 包括文件引用、大小、图片缩放、附件完整性与访问范围检查。按上文运行 `./dev.sh ui`，其中 testReceivedFiles 使用合成的桌面会话，在模拟器检查图片、带空格和中文的文件名、文本预览和系统导出。该测试会在模拟器相册添加一张应用标记图片，在「我的 iPhone」为当前目标时还会保存测试文本。请使用测试专用模拟器。

1.14 需同步更新 iOS 和每台接收附件的 Mac 主机，沿用已有配对和中继。新装主机默认完整访问。附件保存在主机私有目录的 attachments 子目录，备份和迁移时与 state.json 一并保护。请预留磁盘空间。回滚旧主机前先清空队列，旧版不支持带附件的消息。

1.13 恢复「项目分布」的紧凑行距，改为长按整行排序。只需更新 iOS，沿用已有排序、主机和配对。用 testGroupOrder 验证行距、整行拖动和首页排序。

1.12 的会话归档需更新 Go 主机和 iOS。只需升级 Go 主机即可调整移动任务权限。两项均沿用已有配对和中继。TestMobileDesktopRoundTrip 使用隔离的 App Server 验证手机归档、桌面归档列表及取消归档后的原线程恢复。

1.11 的项目组拖拽排序只需更新 iOS，沿用现有配对、Go 主机和中继。可在隔离的 UI 测试中用 testGroupOrder 验证拖动、首页菜单顺序、当前筛选和重启后的顺序。

1.10 的空白会话入口、首条消息与会话一起保存、桌面短标题和项目移除同步需升级 Go 主机及 iOS，沿用已有配对和中继。新版手机连接旧主机时仍可在首次发送时分两次创建和入队，标题使用首条消息。旧手机连接新主机仍只创建标题草稿。

Apple Development 团队 4KWT6HL672，叶证书 SHA-1 为 F819C0842C0FAC385565783C2CE60FB902D8F241。主机标识 cc.raoqu.codex-mobile.host，iOS 标识 cc.raoqu.codex-mobile，内嵌扩展 PlugIns/Share.appex 标识 cc.raoqu.codex-mobile.Share。两者使用同团队的钥匙串访问组 `$(AppIdentifierPrefix)cc.raoqu.codex-mobile.sharing`，主应用保留原私有组作为第一组。控制中心扩展 PlugIns/Controls.appex 标识 cc.raoqu.codex-mobile.Controls，只与主应用共享 `$(AppIdentifierPrefix)cc.raoqu.codex-mobile.control-hosts` 钥匙串组。两个扩展和主应用分别验签。主机和模拟器包通过 scripts/sign.sh 使用钥匙串固定签名，真机包由 Xcode 开发签名后校验同一证书。

Mac 主机升级前，用 `scripts/host.req` 验证新旧文件的证书和标识，再核对两者的 `TeamIdentifier`、`Identifier` 和 `designated =>`（DR）是否一致。首次安装只核对新文件与上述配置。验签失败或身份变化时停止发布。更换证书或启动路径须先说明重新授权风险并取得用户明确同意。签名身份稳定也无法保证所有权限都能延续。

发布清单使用仓库外的 P-256 私钥 SIGNING_KEY_FILE，默认 ~/.config/codex-mobile/release.key。固定公钥文件 scripts/release.pub 的 SHA-256 为 2f88ec81588050dc85c4527cce3d0e6f376b1f8a5aefa0ebae2c1167b45e8c98。私钥首次独立配置，目录 0700，文件 0600，由维护者备份。构建不会补建私钥。更换身份前单独审核公钥和已知指纹。

```bash
D="$HOME/Library/Application Support/codex-mobile"
codesign --verify --strict -R scripts/host.req dist/macos-arm64/host
codesign -dvv -r- dist/macos-arm64/host
if [ -f "$D/host" ]; then
  codesign --verify --strict -R scripts/host.req "$D/host"
  codesign -dvv -r- "$D/host"
fi
scripts/sign.sh device dist/iphoneos/CodexMobile.app
openssl dgst -sha256 -verify scripts/release.pub -signature dist/SHA256SUMS.sig dist/SHA256SUMS
(cd dist && shasum -a 256 -c SHA256SUMS)
```

## 移动任务权限

MOBILE_SANDBOX 由每台 Mac 的登录服务设置，首次安装、开发和直接运行主机时默认 danger-full-access。升级未传此变量时沿用已安装服务的值。回滚时恢复旧版本的服务配置。若旧服务之前显式设置为 workspace-write，在部署时传入 danger-full-access 即可切换。此设置只影响本服务发起的任务，桌面应用的全局审批设置保持不变。

- workspace-write 可改项目源码。Codex 默认只读保护 .git，限制网络、钥匙串和项目外写入，因此 Git 提交、回环测试和签名部署可能失败。
- danger-full-access 对这台 Mac 上所有可执行任务的项目生效，包括以后注册的项目、既有会话续写及启用的文件入队。所有已配对设备发起的任务都能以当前 Mac 用户权限操作项目之外的文件、访问网络和使用可用的签名身份。只在信任配对设备、项目和数据源时启用。不会授予管理员权限或改变系统隐私授权，不能替代证书、有效配对和设备解锁。

确认没有运行中或排队的任务后，在 Mac 上用当前已签名构建执行以下两条部署命令中的一条。另一台主机单独部署时同样可将变量放在 `./deploy.sh host` 前。切换权限无需更改 iOS 配对。

```bash
# 启用完整访问
MOBILE_SANDBOX=danger-full-access ./deploy.sh
# 恢复工作区限制
MOBILE_SANDBOX=workspace-write ./deploy.sh
```

核对运行中服务可执行 `launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.host" | grep MOBILE_SANDBOX`。权限只影响随后启动的任务。移动任务可以签名和部署其他项目。更新正在承载该任务的 Codex Mobile 主机仍需等待队列清空，在该服务之外完成切换，避免中断当前任务。

### 项目在外置盘或符号链接下

如果会话能打开，但命令启动时报 `symlinked writable roots are not supported`，请在实际执行任务的 Mac 上升级主机。等该机任务和队列清空，在服务外执行 `./deploy.sh host`，另一台 Mac 按[通过 SSH 安装到另一台 Mac](#通过-ssh-安装到另一台-mac)操作。沿用现有沙箱、配对和签名。无需迁移文件、重建项目、升级 iOS 或改动中继。

例如 `~/work` 链接到 `/Volumes/Data/work` 时，侧栏仍可使用 `~/work/repo`。手机新建、续写或创建分支时，主机用 `/Volumes/Data/work/repo` 作为工作目录。已结束的请求不会重放，核对原会话的执行进度后再继续。手机可以打开助手按两种路径引用的项目产物，项目内的子链接仍受限制。直接在桌面应用中启动的任务由桌面端管理。

如目录仍不可用，在该 Mac 上用 `cd "$HOME/work/repo" && pwd -P` 核对目标，检查磁盘挂载位置与目录权限。手机提示等待时，在 Mac 上核对 host 的磁盘访问请求。断链或目标变化时先恢复正确挂载，再刷新手机项目列表。工作区模式仍限制网络与 Git 元数据写入。

`./dev.sh check` 中的 TestInstalledSymlinkWorkspace 使用本地响应夹具，让独立和桌面 CLI 在上级目录为链接的临时项目中实际写文件。TestMobileDesktopRoundTrip、TestWorkspaceTargetChanged、TestFolderConsentBeforeStartup 与 TestSymlinkProjectFiles 分别覆盖原线程续写和分支、目标变更、等待授权以及项目文件读取范围。

## Mac 与手机直连

仅更新兼容现有主机的 iOS 客户端时，先用干净提交执行 `./build.sh`，再执行 `SIMULATOR_ID=<模拟器UDID> IOS_DEVICE_ID=<真机UDID> ./deploy.sh ios`。两项设备参数可只指定其中一项。此模式验证提交、发布清单和签名，只安装到指定设备，保留配对，不切换 Mac 服务。可在主机有排队任务时使用。安装后核对应用版本，主机健康检查使用当前运行的主机提交。主机有变更时仍需在队列清空后按下方流程更新主机。

在已登录图形桌面的当前用户下运行 `./deploy.sh`。默认安装 Mac 用户登录服务和 iPhone 模拟器版。设置 IOS_DEVICE_ID 后还会通过 devicectl 安装真机开发版。获取设备 ID 用 `xcrun devicectl list devices`。真机需已配对、开启开发者模式、允许开发签名，安装期间可能需要解锁。若真机安装失败，已验证的主机和模拟器仍可用。

```bash
./dev.sh check
./build.sh
IOS_DEVICE_ID=<已配对的设备ID> ./deploy.sh
open "$HOME/Library/Application Support/codex-mobile/pair.png"
```

Mac 安装根目录为 ~/Library/Application Support/codex-mobile，版本目录 releases/提交-时间戳，current 指向当前版本目录。部署时把签名主机复制到同一文件系统的临时文件，验签并与版本目录中的文件逐字节比较后，原子替换固定启动文件 host。回滚时同步恢复该文件、版本指针及相应的服务定义。以当前用户通过 ~/Library/LaunchAgents/cc.raoqu.codex-mobile.host.plist 启动。部署会记录 codex 与 node 的实际位置，升级 Node 后可重新部署。主机默认监听 0.0.0.0:8765，仅接受私网及回环。MOBILE_LISTEN 可指定固定 IPv4 地址和端口。开启桌面同步时直接展示桌面项目。旧版部署自动注册的「移动应用 / codex-mobile」在匹配原安装目录、没有会话且未自定义分组时隐藏，保留原记录。工作区搬迁后，已隐藏的空记录保持隐藏。首次以 MOBILE_DESKTOP=0 独立运行时仍注册当前工程。首次访问受 macOS 保护的项目目录时系统可能询问权限。日志为 host.log，数据为 state.json，认证为 identity.json。MOBILE_INBOX 默认未开启。

手机打开「二狗子」，允许局域网和相机，扫描 Mac 上的 pair.png。也可将同目录的 pair.json 仅通过可信通道粘贴进手机。模拟器自动使用回环地址。配对地址优先使用 PAIR_ADDRESS，默认取 IPv4 默认路由的网卡地址，再回退到 en0。MOBILE_HOST_NAME 默认取 LocalHostName。地址变动或改用 VPN 时用以下命令重新生成配对码。不会更换原有身份。

```bash
D="$HOME/Library/Application Support/codex-mobile"
umask 077
"$D/current/host" pair https://10.0.0.14:8765
xcrun swift "$D/current/qr.swift" "$D/pair.json"
open "$D/pair.png"
```

二维码等同于提交任务的授权，勿公开分享。解除配对仅删除本机钥匙串条目。泄露或证书到期时停止服务，将 identity.json、pair.json、pair.png 移出并妥善保管或销毁，重新部署并为所有客户端重新配对。保留 state.json 和原有 Codex 数据。

## 限时远程安装

为机主已登记的 iPhone 发布时，先按上节检查直装。`./deploy.sh ios` 仅负责直装。因网络不可达而无法直装时，由执行发布的 Codex 按下列步骤开通安装页。若安装后失联，先核对已装版本，避免重复更新。

1. 核对工作区干净、`dist/COMMIT` 与 HEAD 一致，按「构建与身份」验证签名清单和文件。解包 `dist/iphoneos/CodexMobile.ipa`，用 `scripts/sign.sh device` 验证其中的主应用、分享和控制中心扩展。用 `security cms -D -i` 分别检查三个 `embedded.mobileprovision` 的团队、有效期和 `ProvisionedDevices`，确认都包含目标 UDID。任一检查失败都停止发布，保留原应用。
2. 按[公网中继](#公网中继)选择 SSH 目标，严格校验主机密钥。从 Mac 的 `pair.json` 读取 `relay` 的 WSS 域名，核实服务器的项目归属、Caddy 专用站点及受信任的 HTTPS 证书。先检查直连和中继健康。目标缺失或不匹配时停止，禁止改用第三方托管、公开下载目录或临时证书。
3. 在服务器 `/run` 的 tmpfs 中建本次专用目录，权限 0700。为安装页、清单、图标和原签名 IPA 分别生成不可猜测的随机文件名。页面的「安装更新」链接使用 `itms-services://?action=download-manifest&url=<编码后的清单 HTTPS 地址>`。清单使用 XML plist，按包内 Info.plist 填写应用标识、构建号和名称，所有资源使用 HTTPS。清单返回 `text/xml`，IPA 返回 `application/octet-stream`。
4. 用服务器端 `systemd-run` 定时在两小时后删除本次文件及临时路由，核实定时器已激活及到期时间。仅在项目域名下通过 Caddy 本机管理接口添加带唯一 ID 的临时静态路由，根目录只含上述分发文件，严禁上传配对文件、令牌或私钥。只允许 GET 和 HEAD，禁用目录浏览、缓存、索引及链接日志。核对其他路由未变，不改永久站点配置或重启中继。启用和撤回时共用 Caddy 的长连接可能短暂重连。
5. 从外网验证页面、清单、完整及分段下载。核对 IPA 的 SHA-256 与签名清单一致，确认无随机文件名的请求返回 404、未授权的 `/v1/tunnel` 返回 401，并复测直连和 WSS 的 HTTPS、SSE。任一步失败时立即清理本次文件并按唯一 ID 撤回已添加的路由，复查原服务。不要覆盖其他发布或无关配置。
6. 仅向机主提供可点击的安装页链接、版本、构建号和北京时间到期时刻，提醒勿转发。在 iPhone 上用 Safari 打开，点「安装更新」并确认系统的「安装」，保留原应用和配对。页面可用或下载成功时仍标记真机安装待确认，收到机主确认或查到设备已装版本后再报告成功。真实地址、设备号和临时链接均不得入库。

## Mac 菜单栏与独立中继

### 选择可分享的文件

- 给已获准查看 iOS 源码的朋友提供 `dist/CodexMobile-Setup.zip`。内含 INIT.md、发布公钥、Mac 安装包、iOS 源码包及这两个包的签名。仅装 Mac 时只提供下一节列出的三个文件。
- 给需要完整源码的人提供 `dist/CodexMobile-Source.zip`。由当前提交导出，无 .git、旧版本、提交者和标签信息。源码包含公开验签配置、团队标识和应用标识。开发签名的 Mac 程序另含签名者证书身份。分享 Git 历史会一并公开旧配置示例与作者邮箱。不要将完整仓库目录或工作区压缩分发。
- 新增两个 ZIP 均生成同名 `.sig`。将签名与压缩包一起提供，另行核对公钥指纹后执行 `openssl dgst -sha256 -verify release.pub -signature 文件名.zip.sig 文件名.zip`。完整安装包也要分别核对内层签名。
- `scripts/check-share.py` 检查 Git 跟踪的文件和构建出的源码、Mac、iOS 源码归档，拦截常见凭据格式、运行数据、私钥、描述文件和固定的中继目标。规则仅覆盖已知特征，分发前仍应检查文件列表和提交内容。切勿分发开发版 IPA、整份 dist、本机导出的中继部署包、主机目录、配对二维码或截图。

### 朋友的 Mac

接收方的 AI 可按 [INIT.md](INIT.md) 完成准备、安装、配置、换服和验收。指南也随 Mac 包分发。通过可信渠道提供 `dist/CodexMobile-Mac.zip`、同名 `.sig` 和 `scripts/release.pub`，单独核对上文固定公钥指纹。压缩包内含 Mac 主机、菜单栏、Linux 中继、指南和安装所需的脚本、公钥与签名清单。不要发送整个 dist、.local、配对文件或安装根目录。

接收方使用 Apple Silicon、macOS 14 及以上、Python 3 和 Xcode 命令行工具。先在自己的账户登录桌面 Codex 并打开一个项目。安装包使用 Apple Development 签名，未公证，需在受信任且允许该开发签名的设备上安装。iPhone 客户端另行安装，真机仍需满足开发签名和描述文件要求。

向获准查看 iOS 源码且需要个人构建的朋友另行提供 `dist/CodexMobile-iOS-source.zip` 和同名 `.sig`。构建脚本只从当前提交提取已跟踪的 `ios/`，单独签名。接收方核对签名和 ZIP 注释中的提交，在副本里用自己的 Personal Team 安装。不要用个人工程覆盖仓库或更改发布签名。

```bash
shasum -a 256 release.pub
openssl dgst -sha256 -verify release.pub -signature CodexMobile-Mac.zip.sig CodexMobile-Mac.zip
```

校验通过后解压，在图形桌面双击 `CodexMobile/Install.command`，或进入 CodexMobile 运行 `./deploy.sh host`。安装只使用朋友自己的用户目录和 Codex 登录。默认主机任务具有完整访问，需限制时改用 `MOBILE_SANDBOX=workspace-write ./deploy.sh host`。菜单栏终端图标打开「手机配对」→「显示配对码」，用自己的 iPhone 扫码。未启用中继时需要连接同一局域网。已保存的中继地址随配对码自动导入，手机无需另填。配对码具有主机访问权限，不要发给别人。关闭面板会隐藏配对码。

### AI 代为完成首次部署

按 [INIT.md](INIT.md) 确认 SSH 目标、登录方式、中继域名、服务器权限与手机。密码只在受信终端输入。机主选择密钥或 SSH 用户证书时只使用机主指定的本地文件路径。安装包内的脚本受外层 ZIP 签名保护，使用前先验签。

- 第 3 节通过已安装的 `current/CodexMobileMenu.app/Contents/MacOS/CodexMobileMenu` 执行 `--export-relay 域名 新文件路径`，在授权服务器验签并启动后执行 `--enable-relay 域名`。命令成功后核对 WSS 探测，关闭临时 SSH 会话。
- 第 4 节仅在机主已授权的个人工程副本中使用 Xcode 自动签名。给定 `IOS_TEAM_ID` 和 `IOS_DEVICE_ID` 后，`scripts/pair-device.sh --install-personal 应用路径 配对文件` 验签、安装并重启指定的个人应用导入配对。确认手机实际连接。未连接设备时可扫码，维护者已有的多主机导入方式保持不变。

### 用自己的公网服务器

1. 准备一台支持 Docker Compose v2 的 Linux amd64 或 arm64 服务器，准备独立域名并将 DNS 指向服务器。标准方案让 Caddy 在 80、443 端口申请并提供 HTTPS。确认端口空闲。中继仅监听服务器本机 127.0.0.1:8766，不要在公网开放 8766 或 Mac 的 8765。
2. 点击菜单栏图标，打开「服务器中继」，选择「自建服务器」，输入如 `relay.example.com` 的真实域名，点「导出服务器部署包」。不要填 IP、端口、账号或密钥。Mac 自动使用 `wss://域名/v1/tunnel`。通过可信连接把导出的 `codex-relay.tar.gz` 传到自己的服务器。
3. 在服务器的独立目录执行下列命令。核对 verify.sh 中公钥指纹与本页一致，确认签名和两个文件校验均通过。若已有 HTTPS 代理，请按下方说明只启动 relay。

```bash
tar -xzf codex-relay.tar.gz
cd codex-relay
export RELAY_USER="$(id -u):$(id -g)"
sh verify.sh && chmod 600 routes.json && docker compose up -d --build
docker compose ps
curl -sS -o /dev/null -w '%{http_code}\n' https://relay.example.com/v1/tunnel
```

4. 将上面域名换成实际域名，未认证探测应返回 401。回到菜单栏点「测试并保存」。通过后主机自动启用，手机在局域网重连或重新扫码，关闭手机 Wi-Fi 验证「当前通过中继连接」。Mac 需保持在线。测试失败保留原配置，可用 `docker compose logs --tail=30 caddy` 排查域名和证书。
5. 已有反向代理时用 `docker compose up -d --build relay`，让现有 HTTPS 站点将 /v1/tunnel 代理到 127.0.0.1:8766，保留 WebSocket 升级与 Authorization，不记录认证请求头。已部署旧的私网转发服务可直接选菜单中的「已有中继」，输入完整 WSS 地址或 `https://私网IPv4:端口`，无需部署第二套服务。
6. 每次导出绑定一台 Mac 和一个域名。改域名或更换主机身份后重新导出。停用时选择「仅直连」并保存，手机在局域网连接一次，再在独立服务器目录运行 `docker compose down`。升级和回滚见包内 README。手机与 Mac 均不需要 VPN。以上步骤不访问开发者的服务器。

主机路径及签名要求不变。菜单栏用同一证书、标识 `cc.raoqu.codex-mobile.menu` 和独立的同名 LaunchAgent，在登录桌面运行 `current/CodexMobileMenu.app/Contents/MacOS/CodexMobileMenu`。可用 `launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.menu"` 核实运行状态。回滚到未包含菜单的版本会停用该 LaunchAgent。当前 Mac 主机仍由单独的 LaunchAgent 直接启动安装根目录的 host。

## 通过 SSH 安装到另一台 Mac

目标为已登录图形桌面的 Apple Silicon Mac。使用已核实主机密钥的 SSH 连接，以 Codex 桌面用户运行。目标机需要 Python 3、Swift 命令行工具、已登录的桌面版和至少一个可同步项目。未安装独立 Codex 命令时会使用桌面内置程序。目标机不需要 Go、Git 工作区、iOS 工程或签名私钥。请先在构建机完成检查和签名构建。以下示例将 SSH 别名为 lab-mac 的 Mac 加入主机列表，替换为实际的可信目标。

```bash
set -o pipefail
test "$(cat dist/COMMIT)" = "$(git rev-parse HEAD)" && test -z "$(git status --porcelain)" &&
COPYFILE_DISABLE=1 tar -cf - deploy.sh scripts/host.req scripts/release.pub \
  dist/COMMIT dist/RELEASE dist/qr.swift dist/release.pub dist/macos-arm64 dist/linux-{amd64,arm64} dist/SHA256SUMS dist/SHA256SUMS.sig |
  ssh -o BatchMode=yes -o StrictHostKeyChecking=yes lab-mac 'MOBILE_HOST_NAME=lab-mac python3 -c "
import subprocess, tempfile
with tempfile.TemporaryDirectory() as stage:
    subprocess.run([\"tar\", \"-xf\", \"-\"], cwd=stage, check=True)
    subprocess.run([\"./deploy.sh\", \"host\"], cwd=stage, check=True)
"'
```

目标机核对签名清单中的主机文件、Apple 签名和实际版本，再按本机相同路径安装登录服务。首次仅同步桌面项目，临时发布目录不会加入项目列表。每台 Mac 独立生成身份，不能从另一台主机复制 identity.json、state.json 或 Codex 登录凭据。网络可直连时无需部署中继。

手机点右上角主机名，扫码添加，或从已有列表切换。也可对已配对且解锁的开发设备，安装新版后运行下列命令。它会启动应用并选择第一个主机，保留原有的其他配对。确保开发机和手机都可信。

```bash
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes lab-mac 'cat "$HOME/Library/Application Support/codex-mobile/pair.json"' |
  IOS_DEVICE_ID=<设备ID> scripts/pair-device.sh - "$HOME/Library/Application Support/codex-mobile/pair.json"
```

导入文件临时放在开发机私有目录和手机应用的 Library/Caches/codex-hosts.json。开发机脚本退出和手机导入结束各自清理临时文件。若启动失败请解锁后重试，确认文件已清理。手机普通启动不会导入缓存文件。入库后凭据仅存于本机钥匙串。模拟器部署只替换模拟器自身的配对列表。

## 桌面同步与缓存管理

旧版主机可能对尖括号内路径两端带空格的截图链接返回 404。等任务和队列清空后，在服务外用 `./deploy.sh host` 更新提供文件的 Mac，按下文核对固定路径、签名和健康状态。原图仍在时，回到原会话点「重试」或重新打开链接即可，无需重跑任务、更新 iOS 或中继。`TestPaddedFileDestinations` 检查链接和图片的空格处理，模拟器 testReceivedFiles 用带空格的文件链接验证历史图片下载。

项目根目录使用符号链接时，旧版主机可能把手机创建的会话误标为「仅供查看」。待该 Mac 的任务和队列清空后，用 `./deploy.sh host` 更新主机。同步完成后可在原会话继续输入，无需重新注册项目、重发任务、升级 iOS 或更新中继。`TestMobileSymlinkRoot` 使用临时目录和合成索引检查原会话排队、链接失效、目标变更和目录不匹配。

部署时默认 MOBILE_DESKTOP=1，读取当前用户 CODEX_HOME，默认 ~/.codex。主机使用桌面内置程序 /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex 来续接桌面会话。默认程序不存在时，安装脚本还会查找 /Applications 和 ~/Applications 下的 Codex.app/Contents/Resources/codex。安装位置不同时，可设置 MOBILE_DESKTOP_BIN 后重新部署。未找到正确的桌面程序时历史仍可查看。点「+」进入空白会话后，直接返回不会保存。首次发送并开始执行时才写入桌面线程。桌面项目会在首轮额外发起一次临时的短标题生成请求，可能产生用量。生成前或失败时显示首条消息。手机可在桌面执行时排队，切换桌面会话后，后台进程仍可能持有写锁。确认其他任务已完成再退出占用会话的桌面应用，或在手机上选择「在分支中继续」。主机每约 2 秒同步桌面索引。下拉刷新或重新连接项目列表时会先读取索引。桌面移除项目后，手机草稿随项目隐藏，独立手动注册的目录保留。若桌面列表没有即时变化，可重新打开项目。开发环境默认关闭同步，按需运行 `MOBILE_DESKTOP=1 ./dev.sh`。UI 测试始终使用隔离项目目录和合成数据库。

1.8 的队列引导和默认并行需要更新每台 Go 主机及 iOS。无需改动中继。升级会保留原有身份和配对。旧版项目的调度默认值会一次性迁移为并行，单会话覆盖保留。若项目需要串行，在「⋮」中选择「切换为串行」。查看手机时可下拉刷新，若报告索引不可用，检查 host.log、CODEX_HOME 位置、当前用户对三个 SQLite 文件及 WAL 的读取权限。无需将数据库复制到手机。桌面历史可能包含敏感信息，配对仅限自己的设备。需要关闭桌面同步时使用 `MOBILE_DESKTOP=0 ./deploy.sh`。要清除磁盘历史缓存，可在停止服务后移走安装目录中的 desktop-pages 子目录。切勿删除桌面 SQLite、配对身份或移动任务状态文件。

```bash
D="$HOME/Library/Application Support/codex-mobile"
jq '{desktopProjects: [.projects[]? | select(.desktop and .id != "desktop-inbox" and (.hidden|not))] | length, desktopChats: [.chats[]? | select(.desktop and (.hidden|not))] | length}' "$D/state.json"
du -sh "$D/desktop-pages"
```

## 注册项目、检查与回滚

确认无运行中或排队中的任务后再更换版本、停止服务或注册项目。项目路径只接受 Mac 上已有的可信目录。用同一路径重新 add 可以更改名称或分组。

回滚前按「构建与身份」核对目标版本的 `host`，并检查其 `service.plist` 的 `ProgramArguments[0]`。若指向 `current/host` 或版本目录，不直接回滚到该配置。升级或回滚后，核对 `launchctl print` 的 `program` 为安装根目录下的固定文件 `$D/host`，再按下方命令验签、比较文件并探测服务。

```bash
D="$HOME/Library/Application Support/codex-mobile"
L=cc.raoqu.codex-mobile.host
launchctl bootout "gui/$(id -u)/$L"
"$D/current/host" add 工作 订单系统 "$HOME/Projects/orders"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$L.plist"
launchctl print "gui/$(id -u)/$L"
codesign --verify --strict -R scripts/host.req "$D/host"
cmp "$D/host" "$D/current/host"
"$D/current/host" probe 127.0.0.1:8765 "$("$D/current/host" version)"
ls "$D/releases"
./deploy.sh rollback <旧的版本目录名>
```

常规升级重复验证、提交、构建和部署。主机健康检查会核实配对指纹、提交、认证与 SSE。切换或探测失败时恢复上一个版本及服务定义。首次安装失败时没有旧版。回滚不重写任务数据。手机回滚需要将之前留存的已签名 .app 通过 `xcrun devicectl device install app --device <ID> <旧版.app>` 安装。分发后也可独立运行 host，先执行 `host add 分组 名称 /绝对项目目录`，然后用 `MOBILE_LISTEN=0.0.0.0:8765 host` 启动，使用分发包里的 qr.swift 生成二维码。

## 公网中继

执行 `./deploy.sh relay` 或为机主开通[限时远程安装](#限时远程安装)时，SSH 目标优先使用 `DEPLOY_HOST`，未指定时读取仓库外 `~/.config/codex-mobile/relay-target`，没有目标就停止。文件只写一行 `用户名@主机`，权限为 0600，不写密码或 shell 语句。私网模式使用主机名时另设 `RELAY_IP`。普通直装和朋友自建中继均不读取此文件。开通安装页不执行 `./deploy.sh relay`。

以下是原有的私网转发部署流程。普通公网服务器请优先使用[菜单栏独立中继](#mac-菜单栏与独立中继)。显式设置 MOBILE_RELAY 使用已有转发方式，未设置时保留同一指纹的地址与主动连接选项。

手机只需普通网络。服务器需要能够访问各台 Mac 的私网地址，公网域名指向该服务器，现有 Caddy 在 443 端口提供 HTTPS。脚本集成默认 CADDY_DIR=/www/server 下的 caddy、Caddyfile 和 conf/*.caddy，要求管理接口在 127.0.0.1:2019。使用支持 LoadCredential 的 systemd 和 Python 3。使用已核实密钥的 SSH 连接。以下域名和主机地址为示例。

```bash
export MOBILE_RELAY=wss://codex-mobile.example.com/v1/tunnel
IOS_DEVICE_ID=<设备ID> ./deploy.sh
# 安装另一台 Mac 时，在目标机 ./deploy.sh host 前也设置同一个 MOBILE_RELAY。
DEPLOY_HOST=deploy@relay.example.com RELAY_URL="$MOBILE_RELAY" RELAY_ROUTES="local=10.0.0.10:8765 notebook=10.0.0.22:8765" ./deploy.sh relay
```

local 指发布机，其他名称为 SSH 别名。RELAY_ROUTES 每次传完整列表。发布机分别在目标 Mac 上运行 host relay-verifier，仅向服务端传递验证摘要和私网地址。服务端验签后切换 /opt/codex-mobile/current，启动 codex-mobile-relay.service，监听 127.0.0.1:8766。Caddy 脚本仅管理 conf/codex-mobile.caddy，检查运行配置与磁盘配置一致，确认除该站点之外的路由保持一致。首次等待证书签发后检查公开入口对未授权访问返回 401，再由每台 Mac 经 WSS 校验原始指纹、提交和 SSE。探测失败时恢复原版本，首次部署失败则撤销新服务和新增站点。私网直连仍可用。

升级 Mac 时缺省沿用同一身份原有的中继地址。显式传入空的 MOBILE_RELAY 可取消该配置。手机升级后在局域网内启动一次，旧条目会自动学习地址。无需更换钥匙串条目或重新导入配对。新配对码同时提供直连和中继地址。用 devicectl 启动应用时可附加 --verify-relays，强制只读检查已保存在钥匙串的公网线路。应用在 Library/Caches/codex-relay-check.json 中只记录时间、配对数、检查数与成功数。

手动回滚服务可按下节切换旧版。需要完全下线时，先关闭主机上的中继配置，再用 systemctl disable --now codex-mobile-relay 停止服务，在 CADDY_DIR 中执行 `python3 /opt/codex-mobile/current/relay-site.py codex-mobile.example.com disable` 移除对应站点。公网模式与下述旧式内网中继默认使用相同的服务名和安装目录，不能同时部署。

## 可选的私网 TCP 中继

仅用于手机可访问私网中继的场景。保留 RELAY_URL 为空。通过 DEPLOY_HOST 指定 SSH 目标。RELAY_IP 指定私网监听地址，缺省使用 SSH 目标的主机部分，须为私网 IPv4。可另设 DEPLOY_ROOT、DEPLOY_PORT 和 RELAY_TARGET。需要预先验证 SSH 主机密钥及批处理登录，Linux x86_64 或 aarch64、systemd、OpenSSL、ss 和 coreutils。保持端口位于可信私网。中继不存储密钥、不终止 TLS。

```bash
DEPLOY_HOST=deploy@relay.example.com RELAY_IP=10.0.0.1 RELAY_TARGET=10.0.0.14:8765 ./deploy.sh relay
```

以上示例在 /opt/codex-mobile/releases 下发布签名二进制，切换 current/relay，systemd 单元 codex-mobile-relay，监听 10.0.0.1:8766。脚本检查独占目录、架构和端口，远端验签，切换后验证进程、证书和 /health，再从 Mac 验证认证流。成功后将手机配对地址改成 https://10.0.0.1:8766。远端进程或 TLS 健康失败会切回旧版，首次失败移除新建服务。手工回滚时在中继上执行以下命令。

```bash
cd /opt/codex-mobile
ls releases
ln -sfn releases/<旧的版本目录名> current
cp current/relay.service /etc/systemd/system/codex-mobile-relay.service
systemctl daemon-reload
systemctl restart codex-mobile-relay
systemctl is-active codex-mobile-relay
```
