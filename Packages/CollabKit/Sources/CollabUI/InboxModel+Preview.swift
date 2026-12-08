import CollabCore
import Foundation

public extension InboxModel {
    @MainActor
    static var preview: InboxModel {
        makePreview(serviceOnline: true)
    }

    @MainActor
    static var previewOffline: InboxModel {
        makePreview(serviceOnline: false)
    }

    @MainActor
    static var previewEmptyInbox: InboxModel {
        let model = makePreview(serviceOnline: true)
        model.pending = []
        model.reviews = []
        model.contacts.removeAll { $0.status == .pending }
        return model
    }

    @MainActor
    private static func makePreview(serviceOnline: Bool) -> InboxModel {
        let now = Date()
        let model = InboxModel()
        model.serviceOnline = serviceOnline
        model.address = "10.0.3.7:7443"

        // Contacts: 1 pending pairing + 3 active (1 offline)
        model.contacts = [
            Contact(
                id: "c-zhou",
                nodeID: "9c41f08b3e27a61d5044c2e8f9a1b730d62e418c5f09a2b3c4d5e6f708192a3b",
                name: "周明",
                address: "10.0.3.42:7443",
                status: .pending,
                directory: [],
                lastSeenAt: now.addingTimeInterval(-60)
            ),
            Contact(
                id: "c-lin",
                nodeID: "7f3c9a21e4b805d6123f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d",
                name: "林悦",
                address: "10.0.3.14:7443",
                status: .active,
                directory: [
                    DirectoryEntry(name: "gateway-edge", description: "API 网关与鉴权中间件"),
                    DirectoryEntry(name: "design-tokens", description: "前端组件库与主题配置"),
                ],
                lastSeenAt: now.addingTimeInterval(-180) // 3 分钟前在线
            ),
            Contact(
                id: "c-chen",
                nodeID: "3b8e4d12c7a590f1e2d3c4b5a69788796a5b4c3d2e1f0a9b8c7d6e5f4a3b2c1d",
                name: "陈航",
                address: "10.0.3.29:7443",
                status: .active,
                directory: [
                    DirectoryEntry(name: "order-core", description: "订单状态机与结算服务"),
                    DirectoryEntry(name: "ledger-sync", description: "财务对账同步任务"),
                ],
                lastSeenAt: now.addingTimeInterval(-720) // 12 分钟前在线
            ),
            Contact(
                id: "c-wang",
                nodeID: "5a1d9e04f6b283c7d8e9f0a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f",
                name: "王涛",
                address: "10.0.3.51:7443",
                status: .active,
                directory: [
                    DirectoryEntry(name: "infra-deploy", description: "Kubernetes 发布脚本与 Helm Charts"),
                ],
                lastSeenAt: nil // 离线
            ),
        ]

        // Local projects
        model.projects = [
            Project(
                id: "p-auth",
                name: "auth-service",
                description: "统一登录、JWT 签发与刷新令牌服务",
                path: "/Users/me/work/auth-service",
                excludes: ["*.local"],
                exposed: true
            ),
            Project(
                id: "p-billing",
                name: "billing-api",
                description: "订阅计费与发票回调接口",
                path: "/Users/me/work/billing-api",
                excludes: [],
                exposed: true
            ),
            Project(
                id: "p-notes",
                name: "personal-scratch",
                description: "本地实验脚本（不对外暴露）",
                path: "/Users/me/work/personal-scratch",
                excludes: [],
                exposed: false
            ),
        ]

        // 2 pending approvals
        model.pending = [
            Request(
                id: "01JEX9A1P0PENDING000000001",
                direction: .incoming,
                contactID: "c-lin",
                sessionID: "7f3c9a21-8b04-4e2c-9a10",
                project: "auth-service",
                question: "刷新令牌轮换（refresh token rotation）是在哪个中间件里触发的？如果旧令牌被重放，系统是只吊销当前令牌还是整条会话链一起吊销？另外前端网关需要透传哪些自定义 Header 才能正确命中风控日志？",
                status: .awaitingApproval,
                createdAt: now.addingTimeInterval(-900),
                expiresAt: now.addingTimeInterval(6300) // 剩余 1 小时 45 分
            ),
            Request(
                id: "01JEX9A2P0PENDING000000002",
                direction: .incoming,
                contactID: "c-chen",
                sessionID: "4e91b208-2d1c-48f3-b77e",
                project: "billing-api",
                question: "发票异步回调失败后的退避重试间隔和最大重试次数分别是多少？",
                status: .awaitingApproval,
                createdAt: now.addingTimeInterval(-5400),
                expiresAt: now.addingTimeInterval(1800) // 剩余 30 分钟
            ),
        ]

        // 2 reviews: 1 draftReady + 1 held (with secret flag)
        let reviewReq1 = Request(
            id: "01JEX9B1R0REVIEW0000000001",
            direction: .incoming,
            contactID: "c-lin",
            sessionID: "7f3c9a21-8b04-4e2c-9a10",
            project: "auth-service",
            question: "OAuth2 PKCE 校验失败时返回的错误码和 HTTP 状态码是什么？",
            status: .draftReady,
            grantID: "g-once-1",
            createdAt: now.addingTimeInterval(-1200),
            expiresAt: now.addingTimeInterval(6000)
        )
        let reviewDraft1 = Draft(
            id: "d-101",
            requestID: reviewReq1.id,
            version: 1,
            body: "PKCE 校验在 TokenController.exchangeCode 中执行。当 code_verifier 与先前保存的 code_challenge 不匹配时，接口返回 HTTP 400，响应体 error 为 \"invalid_grant\"，错误细分码为 \"AUTH_PKCE_MISMATCH\"。",
            sources: [
                SourceRef(path: "Sources/Auth/TokenController.swift", startLine: 112, endLine: 146),
                SourceRef(path: "Sources/Auth/AuthErrors.swift", startLine: 28, endLine: 41),
            ],
            sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            author: .executor,
            flags: []
        )

        let reviewReq2 = Request(
            id: "01JEX9B2R0REVIEW0000000002",
            direction: .incoming,
            contactID: "c-chen",
            sessionID: "a210f4c3-911e-4b22-8f12",
            project: "billing-api",
            question: "Webhook 签名校验使用的 header 名称和默认测试密钥配置在哪里？",
            status: .held,
            grantID: "g-sess-2",
            createdAt: now.addingTimeInterval(-600),
            expiresAt: now.addingTimeInterval(6600)
        )
        let reviewDraft2 = Draft(
            id: "d-102",
            requestID: reviewReq2.id,
            version: 1,
            body: "签名通过请求头 X-Billing-Signature (HMAC-SHA256) 校验。本地联调密钥通过环境变量 BILLING_WEBHOOK_SECRET 注入（请删除草稿中自动带出的示例 token=whsec_test_9f8a7b6c5d4e3f2a1b0c 后再发送）。",
            sources: [
                SourceRef(path: "Sources/Billing/WebhookVerifier.swift", startLine: 18, endLine: 52),
                SourceRef(path: "Config/webhook.sample.yaml", startLine: 4, endLine: 12),
            ],
            sha256: "8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4",
            author: .executor,
            flags: [
                .secret(pattern: "token= assignment (whsec_test_...)"),
            ]
        )

        model.reviews = [
            ReviewItem(request: reviewReq1, draft: reviewDraft1),
            ReviewItem(request: reviewReq2, draft: reviewDraft2),
        ]

        // 2 active sessions (grants)
        model.sessions = [
            Grant(
                id: "g-sess-1",
                contactID: "c-lin",
                sessionID: "7f3c9a21-8b04-4e2c-9a10",
                project: "auth-service",
                kind: .session,
                createdAt: now.addingTimeInterval(-2400),
                expiresAt: now.addingTimeInterval(6 * 3600 + 20 * 60),
                idleTimeout: 3600,
                lastUsedAt: now.addingTimeInterval(-240)
            ),
            Grant(
                id: "g-sess-2",
                contactID: "c-chen",
                sessionID: "a210f4c3-911e-4b22-8f12",
                project: "billing-api",
                kind: .session,
                createdAt: now.addingTimeInterval(-3600),
                expiresAt: now.addingTimeInterval(4 * 3600 + 50 * 60),
                idleTimeout: 3600,
                lastUsedAt: now.addingTimeInterval(-600)
            ),
        ]

        // 4 outbox requests in different statuses (1 sent with reply)
        let out1 = Request(
            id: "01JEX9C1O0OUTBOX0000000001",
            direction: .outgoing,
            contactID: "c-lin",
            sessionID: "901a4f2c-3d18-4b09-8c11",
            project: "gateway-edge",
            question: "网关限流在按租户维度统计时，突发流量桶容量（burst）默认配置是多少？",
            status: .sent,
            createdAt: now.addingTimeInterval(-1500),
            expiresAt: now.addingTimeInterval(5700)
        )
        let out2 = Request(
            id: "01JEX9C2O0OUTBOX0000000002",
            direction: .outgoing,
            contactID: "c-chen",
            sessionID: "901a4f2c-3d18-4b09-8c11",
            project: "order-core",
            question: "部分退款场景下 OrderSettled 事件会重新发一次还是走单独的 RefundSettled？",
            status: .processing,
            createdAt: now.addingTimeInterval(-300),
            expiresAt: now.addingTimeInterval(6900)
        )
        let out3 = Request(
            id: "01JEX9C3O0OUTBOX0000000003",
            direction: .outgoing,
            contactID: "c-wang",
            sessionID: "412b8e19-7a02-4c31-9f44",
            project: "infra-deploy",
            question: "预发环境的 Ingress TLS 证书是 cert-manager 自动续期还是手动 Secret？",
            status: .awaitingApproval,
            createdAt: now.addingTimeInterval(-180),
            expiresAt: now.addingTimeInterval(7020)
        )
        let out4 = Request(
            id: "01JEX9C4O0OUTBOX0000000004",
            direction: .outgoing,
            contactID: "c-chen",
            sessionID: "308c7d05-5e64-41a7-b290",
            project: "ledger-sync",
            question: "可以导出上个月生产库的原始对账明细表吗？",
            status: .rejected,
            createdAt: now.addingTimeInterval(-5400),
            expiresAt: now.addingTimeInterval(1800)
        )
        model.outbox = [out1, out2, out3, out4]

        model.outboxReplies = [
            out1.id: Reply(
                requestID: out1.id,
                body: "租户级限流采用令牌桶算法，默认稳态速率为 120 req/s，突发桶容量 burst 默认为 240（即 2 秒配额）。高优租户可通过 tenants.yaml 中的 rate_limit.burst 覆盖，上限为 1000。",
                sources: [
                    SourceRef(path: "internal/ratelimit/tenant_bucket.go", startLine: 34, endLine: 67),
                    SourceRef(path: "config/tenants.default.yaml", startLine: 11, endLine: 19),
                ],
                sha256: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
                mode: .reviewed,
                sentAt: now.addingTimeInterval(-1320),
                fetchedAt: now.addingTimeInterval(-1300)
            ),
        ]

        // Wire interactive preview actions so CollabUIDemo behaves realistically.
        model.actions = InboxActions()
        model.actions.setServiceRunning = { [weak model] running in
            model?.serviceOnline = running
        }
        model.actions.decide = { [weak model] requestID, decision in
            guard let model else { return }
            if let idx = model.pending.firstIndex(where: { $0.id == requestID }) {
                let req = model.pending.remove(at: idx)
                if decision == .allowSession {
                    let grant = Grant(
                        id: "g-mock-\(Int.random(in: 100...999))",
                        contactID: req.contactID,
                        sessionID: req.sessionID,
                        project: req.project,
                        kind: .session,
                        createdAt: Date(),
                        expiresAt: Date().addingTimeInterval(8 * 3600),
                        idleTimeout: 3600,
                        lastUsedAt: Date()
                    )
                    model.sessions.append(grant)
                }
            }
        }
        model.actions.saveDraft = { [weak model] requestID, body in
            guard let model, let idx = model.reviews.firstIndex(where: { $0.request.id == requestID }) else { return }
            model.reviews[idx].draft.body = body
            model.reviews[idx].draft.version += 1
            model.reviews[idx].draft.author = .owner
        }
        model.actions.approveSend = { [weak model] requestID, _ in
            model?.reviews.removeAll { $0.request.id == requestID }
        }
        model.actions.rejectDraft = { [weak model] requestID in
            model?.reviews.removeAll { $0.request.id == requestID }
        }
        model.actions.revokeGrant = { [weak model] grantID in
            model?.sessions.removeAll { $0.id == grantID }
        }
        model.actions.acceptPairing = { [weak model] contactID in
            guard let model, let idx = model.contacts.firstIndex(where: { $0.id == contactID }) else { return }
            model.contacts[idx].status = .active
            model.contacts[idx].lastSeenAt = Date()
        }
        model.actions.rejectPairing = { [weak model] contactID in
            model?.contacts.removeAll { $0.id == contactID }
        }
        model.actions.createInvite = { [weak model] in
            let addr = model?.address.isEmpty == false ? (model?.address ?? "10.0.3.7:7443") : "10.0.3.7:7443"
            return "collabinbox://pair?addr=\(addr)&fp=6e8b4f21a9c03d7e5b12a4f8c901d2e3&code=K8M3P9QX&name=MyMac"
        }
        model.actions.addProject = { [weak model] in
            guard let model else { return }
            let n = model.projects.count + 1
            model.projects.append(
                Project(
                    id: "p-new-\(n)",
                    name: "project-\(n)",
                    description: "新添加的本地项目目录",
                    path: "/Users/me/work/project-\(n)",
                    exposed: true
                )
            )
        }
        model.actions.setProjectExposed = { [weak model] projectID, exposed in
            guard let model, let idx = model.projects.firstIndex(where: { $0.id == projectID }) else { return }
            model.projects[idx].exposed = exposed
        }
        model.actions.quit = {}

        return model
    }
}
