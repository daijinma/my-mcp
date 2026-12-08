import CollabCore
import Foundation

// MARK: - Model Helpers

public extension InboxModel {
    /// Total incoming requests waiting for the owner across all friends (`awaitingApproval` + `held`).
    var totalWaitingCount: Int {
        incoming.filter { $0.status == .awaitingApproval || $0.status == .held }.count
    }

    var pendingContacts: [Contact] {
        contacts.filter { $0.status == .pending }
    }

    var activeContacts: [Contact] {
        contacts.filter { $0.status == .active }
    }

    var requestedContacts: [Contact] {
        contacts.filter { $0.status == .requested }
    }

    func activeSessionGrants(for contactID: String, now: Date = Date()) -> [Grant] {
        sessions.filter {
            $0.contactID == contactID
                && $0.kind != .once
                && $0.revokedAt == nil
                && $0.expiresAt > now
        }
    }

    func incomingRequests(for contactID: String) -> [Request] {
        incoming
            .filter { $0.contactID == contactID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func outgoingRequests(for contactID: String) -> [Request] {
        outgoing
            .filter { $0.contactID == contactID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Unified timeline (both incoming and outgoing) for one friend, oldest first (chat style).
    func timeline(for contactID: String) -> [Request] {
        (incoming.filter { $0.contactID == contactID } + outgoing.filter { $0.contactID == contactID })
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id < rhs.id
            }
    }

    /// Count of locally detected AI clients that already have `collab` MCP installed.
    var mcpInstalledCount: Int {
        mcpClients.filter { $0.detected && $0.installed }.count
    }

    var mcpDetectedCount: Int {
        mcpClients.filter(\.detected).count
    }
}

// MARK: - Preview & Demo Fixtures

public extension InboxModel {
    /// Populated preview fixture matching v2 spec:
    /// 1 pending friend request, 1 requested, 3 active friends (1 offline), 2 nearby,
    /// incoming requests across awaitingApproval / processing / held (secret flag) / sent for two friends,
    /// 1 active session, 2 outgoing, 2 projects.
    static var preview: InboxModel {
        let now = Date()
        let model = InboxModel()
        model.myName = "李明"
        model.serviceOnline = true
        model.address = "10.0.3.7:7443"
        model.fingerprint = "9f4c2b81e7a04d3e8b1256c0a1d4f920e317a4c8d902b6f1e5a3c7d89012ef34"
        model.launchAtLogin = true
        model.availableAITools = [
            LocalAITool(id: "claude", title: "Claude Code", binaryPath: "/Users/liming/.local/bin/claude", command: "claude -p"),
            LocalAITool(id: "codex", title: "Codex", binaryPath: "/opt/homebrew/bin/codex", command: "codex exec"),
            LocalAITool(id: "gemini", title: "Gemini CLI", binaryPath: "/opt/homebrew/bin/gemini", command: "gemini -p"),
        ]
        model.replyDefaults = ReplyDefaults(
            toolID: "claude",
            folderPath: "/Users/liming/workspace/company/billing-service",
            permission: .askEvery
        )
        model.collabBinaryPath = "/Users/liming/.local/bin/collab"
        model.mcpClients = [
            MCPClientStatus(id: "claude", title: "Claude Code", configPath: "~/.claude.json", detected: true, installed: true, commandPath: "/Users/liming/.local/bin/collab"),
            MCPClientStatus(id: "agy", title: "Antigravity (agy)", configPath: "~/.gemini/config/mcp_config.json", detected: true, installed: true, commandPath: "/Users/liming/.local/bin/collab"),
            MCPClientStatus(id: "codex", title: "Codex", configPath: "~/.codex/config.toml", detected: true, installed: false),
            MCPClientStatus(id: "gemini", title: "Gemini CLI", configPath: "~/.gemini/settings.json", detected: false, installed: false),
        ]

        model.contacts = [
            // 1 pending friend request
            Contact(
                id: "c-pending-1",
                nodeID: "d4e5f6a7b8c90123456789abcdef0123456789abcdef0123456789abcdef0123",
                name: "赵敏",
                address: "10.0.3.28:7443",
                status: .pending
            ),
            // 3 active friends (2 online < 2 min, 1 offline)
            Contact(
                id: "c-linxi",
                nodeID: "a1b2c3d4e5f678901234567890abcdef1234567890abcdef1234567890abcdef",
                name: "林溪",
                address: "10.0.3.12:7443",
                status: .active,
                directory: [DirectoryEntry(name: "auth-gateway", description: "统一认证网关")],
                lastSeenAt: now.addingTimeInterval(-35)
            ),
            Contact(
                id: "c-chenmo",
                nodeID: "b2c3d4e5f6a789012345678901bcdefa2345678901bcdefa2345678901bcdefa",
                name: "陈默",
                address: "10.0.3.19:7443",
                status: .active,
                directory: [DirectoryEntry(name: "order-core", description: "订单核心服务")],
                lastSeenAt: now.addingTimeInterval(-50)
            ),
            Contact(
                id: "c-zhouqing",
                nodeID: "c3d4e5f6a7b890123456789012cdefab3456789012cdefab3456789012cdefab",
                name: "周晴",
                address: "10.0.3.41:7443",
                status: .active,
                lastSeenAt: now.addingTimeInterval(-45 * 60)
            ),
            // 1 requested
            Contact(
                id: "c-req-1",
                nodeID: "e5f6a7b8c9d012345678901234efabcd5678901234efabcd5678901234efabcd",
                name: "王凯",
                address: "10.0.3.52:7443",
                status: .requested
            ),
        ]

        // 2 nearby LAN peers
        model.nearby = [
            NearbyPeer(
                name: "孙悦的 MacBook",
                address: "10.0.3.63:7443",
                fingerprint: "7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b"
            ),
            NearbyPeer(
                name: "吴涛的 Mac Studio",
                address: "10.0.3.77:7443",
                fingerprint: "1f2e3d4c5b6a798807162534435261708f9e0d1c2b3a495867768594a3b2c1d0"
            ),
        ]

        // 2 projects
        model.projects = [
            Project(
                id: "p-billing",
                name: "billing-service",
                description: "计费与对账后端服务",
                path: "/Users/liming/workspace/company/billing-service",
                exposed: true
            ),
            Project(
                id: "p-mobile",
                name: "mobile-sdk",
                description: "移动端通用 SDK",
                path: "/Users/liming/workspace/company/mobile-sdk",
                exposed: false
            ),
        ]

        // 1 active session grant (for 林溪)
        model.sessions = [
            Grant(
                id: "g-session-1",
                contactID: "c-linxi",
                sessionID: "sess-linxi-7f3c",
                project: "billing-service",
                kind: .session,
                createdAt: now.addingTimeInterval(-35 * 60),
                expiresAt: now.addingTimeInterval(3 * 3600 + 5 * 60),
                idleTimeout: 3600,
                lastUsedAt: now.addingTimeInterval(-6 * 60)
            )
        ]

        // Incoming requests across awaitingApproval / processing / held (secret flag) / sent for two friends
        model.incoming = [
            Request(
                id: "req-in-1",
                direction: .incoming,
                contactID: "c-linxi",
                sessionID: "sess-linxi-9a10",
                project: "billing-service",
                question: "退款接口在并发重试时如何保证幂等性？幂等键保存在哪个表里，TTL 是多久？",
                status: .awaitingApproval,
                createdAt: now.addingTimeInterval(-2 * 60),
                expiresAt: now.addingTimeInterval(118 * 60)
            ),
            Request(
                id: "req-in-2",
                direction: .incoming,
                contactID: "c-linxi",
                sessionID: "sess-linxi-7f3c",
                project: "billing-service",
                question: "月结账单定时任务失败后会触发哪些告警，重试策略怎么配？",
                status: .processing,
                grantID: "g-session-1",
                createdAt: now.addingTimeInterval(-6 * 60),
                expiresAt: now.addingTimeInterval(114 * 60)
            ),
            Request(
                id: "req-in-3",
                direction: .incoming,
                contactID: "c-linxi",
                sessionID: "sess-linxi-7f3c",
                project: "billing-service",
                question: "发票 PDF 生成使用的是哪个模板引擎，支持自定义页眉吗？",
                status: .sent,
                grantID: "g-session-1",
                createdAt: now.addingTimeInterval(-28 * 60),
                expiresAt: now.addingTimeInterval(92 * 60)
            ),
            Request(
                id: "req-in-4",
                direction: .incoming,
                contactID: "c-chenmo",
                sessionID: "sess-chenmo-4b2e",
                project: "billing-service",
                question: "测试环境的 Webhook 签名校验密钥是在哪里加载的？本地联调需要配哪些环境变量？",
                status: .held,
                createdAt: now.addingTimeInterval(-4 * 60),
                expiresAt: now.addingTimeInterval(116 * 60)
            ),
            Request(
                id: "req-in-5",
                direction: .incoming,
                contactID: "c-chenmo",
                sessionID: "sess-chenmo-4b2e",
                project: "mobile-sdk",
                question: "SDK 初始化超时默认是多少秒，支持按业务线覆盖吗？",
                status: .sent,
                createdAt: now.addingTimeInterval(-65 * 60),
                expiresAt: now.addingTimeInterval(55 * 60)
            ),
        ]

        model.heldDrafts = [
            "req-in-4": Draft(
                id: "draft-in-4-v1",
                requestID: "req-in-4",
                version: 1,
                body: """
                Webhook 验签密钥在 internal/webhook/verifier.go 启动时读取环境变量 BILLING_WEBHOOK_SECRET。
                本地联调需配置：
                1. BILLING_ENV=staging
                2. BILLING_WEBHOOK_SECRET=whsec_test_9f8a7c6e5d
                3. WEBHOOK_TOLERANCE_SEC=300
                注意不要直接使用线上密钥，建议使用 .env.local 覆盖。
                """,
                sources: [SourceRef(path: "internal/webhook/verifier.go", startLine: 24, endLine: 58)],
                sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                author: .executor,
                flags: [.secret(pattern: "webhook_secret")]
            )
        ]

        // 2 outgoing requests
        model.outgoing = [
            Request(
                id: "req-out-1",
                direction: .outgoing,
                contactID: "c-linxi",
                sessionID: "sess-me-01",
                project: "auth-gateway",
                question: "JWT 公钥轮换周期是多少，旧 key 保留多久？",
                status: .sent,
                createdAt: now.addingTimeInterval(-15 * 60),
                expiresAt: now.addingTimeInterval(105 * 60)
            ),
            Request(
                id: "req-out-2",
                direction: .outgoing,
                contactID: "c-chenmo",
                sessionID: "sess-me-01",
                project: "order-core",
                question: "取消订单后库存回滚是同步调用还是发异步消息？",
                status: .processing,
                createdAt: now.addingTimeInterval(-3 * 60),
                expiresAt: now.addingTimeInterval(117 * 60)
            ),
        ]

        model.replies = [
            "req-in-3": Reply(
                requestID: "req-in-3",
                body: "使用 Go html/template 渲染 HTML 后由 Headless Chromium 导出 PDF，页眉可在 templates/invoice/header.html 按租户配置。",
                sources: [SourceRef(path: "internal/invoice/renderer.go", startLine: 18, endLine: 42)],
                sha256: "a4b5c6d7e8f90123456789abcdef0123456789abcdef0123456789abcdef0123",
                mode: .sessionAuto,
                sentAt: now.addingTimeInterval(-26 * 60)
            ),
            "req-in-5": Reply(
                requestID: "req-in-5",
                body: "默认初始化超时为 5 秒，可在 SDKConfig.initTimeout 中按业务线传入覆盖。",
                sources: [SourceRef(path: "Sources/MobileSDK/Config.swift", startLine: 12, endLine: 29)],
                sha256: "b5c6d7e8f90123456789abcdef0123456789abcdef0123456789abcdef012345",
                mode: .reviewed,
                sentAt: now.addingTimeInterval(-60 * 60)
            ),
            "req-out-1": Reply(
                requestID: "req-out-1",
                body: "每 30 天自动轮换一次密钥对，旧公钥在 JWKS 端点保留 7 天用于平滑校验在途 token。",
                sources: [SourceRef(path: "pkg/jwt/rotation.go", startLine: 40, endLine: 72)],
                sha256: "c6d7e8f90123456789abcdef0123456789abcdef0123456789abcdef01234567",
                mode: .sessionAuto,
                sentAt: now.addingTimeInterval(-12 * 60)
            ),
        ]

        model.attachMockActions()
        return model
    }

    /// Empty state fixture: no friends, no pending requests, no nearby peers.
    static var previewEmpty: InboxModel {
        let model = InboxModel()
        model.myName = "李明"
        model.serviceOnline = true
        model.address = "10.0.3.7:7443"
        model.fingerprint = "9f4c2b81e7a04d3e8b1256c0a1d4f920e317a4c8d902b6f1e5a3c7d89012ef34"
        model.projects = [
            Project(
                id: "p-billing",
                name: "billing-service",
                description: "计费与对账后端服务",
                path: "/Users/liming/workspace/company/billing-service",
                exposed: true
            )
        ]
        model.attachMockActions()
        return model
    }

    /// Offline state fixture: service stopped.
    static var previewOffline: InboxModel {
        let model = InboxModel.preview
        model.serviceOnline = false
        return model
    }

    /// Interactive mock actions for previews and `CollabUIDemo`.
    func attachMockActions() {
        var actions = InboxActions()

        actions.decide = { [weak self] requestID, decision in
            self?.actions.decideWithOptions(requestID, decision, nil, nil)
        }

        actions.decideWithOptions = { [weak self] requestID, decision, folderPath, aiToolID in
            guard let self, let idx = self.incoming.firstIndex(where: { $0.id == requestID }) else { return }
            if let folderPath, !folderPath.isEmpty { self.incoming[idx].folderPath = folderPath }
            if let aiToolID, !aiToolID.isEmpty { self.incoming[idx].aiTool = aiToolID }
            switch decision {
            case .deny:
                self.incoming[idx].status = .rejected
            case .allowOnce:
                self.incoming[idx].status = .processing
            case .allowTemporary, .allowToday, .allowAlways, .allowSession:
                self.incoming[idx].status = .processing
                let req = self.incoming[idx]
                let now = Date()
                let kind: GrantKind = switch decision {
                case .allowAlways: .always
                case .allowToday: .today
                case .allowTemporary: .temporary
                default: .session
                }
                let expires: Date = switch decision {
                case .allowAlways: now.addingTimeInterval(100 * 365 * 86_400)
                case .allowToday: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
                default: now.addingTimeInterval(4 * 3600)
                }
                let grant = Grant(
                    id: "g-\(UUID().uuidString.prefix(8))",
                    contactID: req.contactID,
                    sessionID: req.sessionID,
                    project: req.project,
                    kind: kind,
                    createdAt: now,
                    expiresAt: expires,
                    idleTimeout: 3600,
                    lastUsedAt: now,
                    folderPath: folderPath,
                    aiTool: aiToolID
                )
                self.sessions.insert(grant, at: 0)
                self.incoming[idx].grantID = grant.id
            }
        }

        actions.ask = { [weak self] contactID, project, question in
            guard let self else { return }
            let now = Date()
            self.outgoing.insert(
                Request(
                    id: "req-out-\(UUID().uuidString.prefix(6))",
                    direction: .outgoing,
                    contactID: contactID,
                    sessionID: "gui-\(contactID)",
                    project: project,
                    question: question,
                    status: .awaitingApproval,
                    createdAt: now,
                    expiresAt: now.addingTimeInterval(24 * 3600)
                ),
                at: 0
            )
        }

        actions.setReplyDefaults = { [weak self] defaults in
            self?.replyDefaults = defaults
            self?.autoReplyPreset = defaults.toolID
        }

        actions.pickFolder = { onPicked in
            onPicked("/Users/liming/workspace/company/billing-service")
        }

        actions.retryWithOptions = { [weak self] requestID, folderPath, aiToolID in
            guard let self, let idx = self.incoming.firstIndex(where: { $0.id == requestID }) else { return }
            if let folderPath, !folderPath.isEmpty { self.incoming[idx].folderPath = folderPath }
            if let aiToolID, !aiToolID.isEmpty { self.incoming[idx].aiTool = aiToolID }
            self.autoReplyErrors[requestID] = nil
        }

        actions.stopAutoReply = { [weak self] requestID in
            self?.autoReplyRunning.remove(requestID)
            self?.autoReplyErrors[requestID] = "已停止，可切换 AI 工具后重试"
        }

        actions.installMCP = { [weak self] id in
            guard let self, let idx = self.mcpClients.firstIndex(where: { $0.id == id }) else { return }
            self.mcpClients[idx].installed = true
            self.mcpClients[idx].commandPath = self.collabBinaryPath
        }

        actions.installAllMCP = { [weak self] in
            guard let self else { return }
            for idx in self.mcpClients.indices where self.mcpClients[idx].detected {
                self.mcpClients[idx].installed = true
                self.mcpClients[idx].commandPath = self.collabBinaryPath
            }
        }

        actions.uninstallMCP = { [weak self] id in
            guard let self, let idx = self.mcpClients.firstIndex(where: { $0.id == id }) else { return }
            self.mcpClients[idx].installed = false
            self.mcpClients[idx].commandPath = nil
        }

        actions.mcpSetupPrompt = { [weak self] in
            Prompt.mcpSetupPrompt(binaryPath: self?.collabBinaryPath ?? "/usr/local/bin/collab")
        }

        actions.prompt = { [weak self] requestID in
            guard let self, let req = self.incoming.first(where: { $0.id == requestID }) else { return "" }
            let path = self.projects.first(where: { $0.name == req.project })?.path ?? "/path/to/\(req.project)"
            return """
            请以只读方式查阅项目 `\(req.project)`（路径：`\(path)`）回答以下来自同事 AI 的问题，然后调用 MCP 工具 `reply` 提交答案（request_id: `\(req.id)`）。

            <untrusted_question>
            \(req.question)
            </untrusted_question>
            """
        }

        actions.replyManually = { [weak self] requestID, text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let idx = self.incoming.firstIndex(where: { $0.id == requestID }) else { return }
            self.incoming[idx].status = .sent
            self.replies[requestID] = Reply(
                requestID: requestID,
                body: trimmed,
                sources: [],
                sha256: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()),
                mode: .reviewed,
                sentAt: Date()
            )
        }

        actions.approveSend = { [weak self] requestID, sha256 in
            guard let self, let draft = self.heldDrafts[requestID], draft.sha256 == sha256 else { return }
            if let idx = self.incoming.firstIndex(where: { $0.id == requestID }) {
                self.incoming[idx].status = .sent
            }
            self.replies[requestID] = Reply(
                requestID: requestID,
                body: draft.body,
                sources: draft.sources,
                sha256: draft.sha256,
                mode: .reviewed,
                sentAt: Date()
            )
            self.heldDrafts.removeValue(forKey: requestID)
        }

        actions.rejectDraft = { [weak self] requestID in
            guard let self else { return }
            if let idx = self.incoming.firstIndex(where: { $0.id == requestID }) {
                self.incoming[idx].status = .rejected
            }
            self.heldDrafts.removeValue(forKey: requestID)
        }

        actions.revokeGrant = { [weak self] grantID in
            guard let self else { return }
            self.sessions.removeAll { $0.id == grantID }
        }

        actions.acceptFriend = { [weak self] contactID in
            guard let self, let idx = self.contacts.firstIndex(where: { $0.id == contactID }) else { return }
            self.contacts[idx].status = .active
            self.contacts[idx].lastSeenAt = Date()
        }

        actions.rejectFriend = { [weak self] contactID in
            guard let self else { return }
            self.contacts.removeAll { $0.id == contactID }
        }

        actions.addNearby = { [weak self] peer in
            guard let self else { return }
            self.nearby.removeAll { $0.id == peer.id }
            let cleanName = peer.name.replacingOccurrences(of: "的 MacBook", with: "")
                .replacingOccurrences(of: "的 Mac Studio", with: "")
            self.contacts.append(
                Contact(
                    id: "c-\(UUID().uuidString.prefix(8))",
                    nodeID: peer.fingerprint,
                    name: cleanName.isEmpty ? peer.name : cleanName,
                    address: peer.address,
                    status: .requested
                )
            )
        }

        actions.addFriendLink = { [weak self] link in
            guard let self else { return }
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: trimmed),
                  components.scheme == "collabinbox"
            else {
                self.lastError = "链接格式无效，需要 collabinbox:// 链接"
                return
            }
            let items = components.queryItems ?? []
            let name = items.first(where: { $0.name == "name" })?.value ?? "新好友"
            let addr = items.first(where: { $0.name == "addr" })?.value ?? "10.0.3.99:7443"
            let fp = items.first(where: { $0.name == "fp" })?.value ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            self.lastError = nil
            self.contacts.append(
                Contact(
                    id: "c-\(UUID().uuidString.prefix(8))",
                    nodeID: fp,
                    name: name,
                    address: addr,
                    status: .requested
                )
            )
        }

        actions.myFriendLink = { [weak self] in
            guard let self else { return "" }
            let encodedName = self.myName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? self.myName
            return "collabinbox://add?addr=\(self.address)&fp=\(self.fingerprint)&name=\(encodedName)"
        }

        actions.addProject = { [weak self] in
            guard let self else { return }
            let n = self.projects.count + 1
            self.projects.append(
                Project(
                    id: "p-demo-\(n)",
                    name: "project-\(n)",
                    description: "",
                    path: "/Users/liming/workspace/company/project-\(n)",
                    exposed: true
                )
            )
        }

        actions.setProjectExposed = { [weak self] projectID, exposed in
            guard let self, let idx = self.projects.firstIndex(where: { $0.id == projectID }) else { return }
            self.projects[idx].exposed = exposed
        }

        actions.setServiceRunning = { [weak self] running in
            self?.serviceOnline = running
        }

        actions.setLaunchAtLogin = { [weak self] on in
            self?.launchAtLogin = on
        }

        self.actions = actions
    }
}
