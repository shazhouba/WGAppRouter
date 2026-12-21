import SwiftUI
import WGAppRouterCore

/// 全局域名 / IP 分流规则管理页（跨所有 App 与终端 CLI 进程生效）
struct GlobalDomainRulesView: View {
    @Bindable var viewModel: AppViewModel

    @State private var editingRule: TargetSubRule?
    @State private var isCreatingNewRule: Bool = false

    private var rules: [TargetSubRule] {
        viewModel.config.globalTargetRules
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部说明与操作栏
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("全局域名 / IP 规则")
                            .font(.title2.weight(.bold))
                        Text("跨所有应用与终端命令行（如 Python、curl、node、git）统一生效；优先级位于单 App 显式策略之后、全局默认模式之前。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        isCreatingNewRule = true
                        editingRule = TargetSubRule(
                            name: "",
                            enabled: true,
                            matchers: [],
                            target: viewModel.config.globalMode == .whitelist ? .tunnel(nil) : .direct
                        )
                    } label: {
                        Label("新增全局规则", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }

                // 推荐一键模板卡片
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.title3)
                        .foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("一键添加：AI 与开发者常用 API 走主隧道")
                            .font(.subheadline.weight(.semibold))
                        Text("包含 Google Gemini API (googleapis.com)、OpenAI、Claude、GitHub、HuggingFace、PyPI、npm 等，解决终端 Python / curl / node 直连超时。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        applyAIAndDevAPIPreset()
                    } label: {
                        Label("一键添加 / 更新", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.small)
                }
                .padding(11)
                .background(.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 8) {
                    Button {
                        applyChinaDirectGlobalPreset()
                    } label: {
                        Label("中国大陆全量直连（geosite-cn + geoip-cn）", systemImage: "globe.asia.australia.fill")
                    }
                    .controlSize(.small)

                    Button {
                        appendQuickGoogleAPIRule()
                    } label: {
                        Label("仅添加 Google / Gemini API 走隧道", systemImage: "bolt.shield")
                    }
                    .controlSize(.small)

                    Spacer()

                    Text("共 \(rules.count) 条（启用 \(rules.filter(\.enabled).count) 条，优先级从上到下）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(18)

            Divider()

            if rules.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                            SubRuleRowCard(
                                index: index,
                                totalCount: rules.count,
                                rule: rule,
                                tunnels: viewModel.config.tunnels,
                                onToggle: { enabled in
                                    viewModel.toggleGlobalTargetRule(id: rule.id, enabled: enabled)
                                },
                                onMoveUp: {
                                    guard index > 0 else { return }
                                    viewModel.moveGlobalTargetRule(from: index, to: index - 1)
                                },
                                onMoveDown: {
                                    guard index < rules.count - 1 else { return }
                                    viewModel.moveGlobalTargetRule(from: index, to: index + 1)
                                },
                                onEdit: {
                                    isCreatingNewRule = false
                                    editingRule = rule
                                },
                                onDelete: {
                                    viewModel.removeGlobalTargetRule(id: rule.id)
                                }
                            )
                        }
                    }
                    .padding(18)
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            SubRuleDetailSheet(
                initialRule: rule,
                tunnels: viewModel.config.tunnels,
                onSave: { saved in
                    viewModel.upsertGlobalTargetRule(saved, insertAtTop: isCreatingNewRule)
                }
            )
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "globe")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("尚未添加全局域名 / IP 规则")
                .font(.headline)
            Text("在白名单模式下，如果你不想把终端里的 Python、curl、node 等工具逐一加入应用列表，直接在这里把目标域名（如 googleapis.com、openai.com、github.com）设为走主隧道即可全系统生效。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 10) {
                Button {
                    applyAIAndDevAPIPreset()
                } label: {
                    Label("一键添加 AI 与开发常用 API", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    isCreatingNewRule = true
                    editingRule = TargetSubRule(
                        name: "",
                        enabled: true,
                        matchers: [],
                        target: .tunnel(nil)
                    )
                } label: {
                    Label("手动新建规则", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(32)
    }

    // MARK: - Presets

    private func applyAIAndDevAPIPreset() {
        let domains = [
            "googleapis.com",
            "generativelanguage.googleapis.com",
            "ai.google.dev",
            "openai.com",
            "chatgpt.com",
            "anthropic.com",
            "claude.ai",
            "github.com",
            "githubusercontent.com",
            "huggingface.co",
            "pypi.org",
            "files.pythonhosted.org",
            "npmjs.org"
        ]
        let presetName = "AI 与开发者常用 API（全局走隧道）"
        let matchers = domains.map { TargetMatcher(type: .domainSuffix, value: $0) }

        if var existing = rules.first(where: { $0.name == presetName }) {
            existing.enabled = true
            existing.matchers = matchers
            existing.target = .tunnel(nil)
            viewModel.upsertGlobalTargetRule(existing, insertAtTop: false)
        } else {
            let newRule = TargetSubRule(
                name: presetName,
                enabled: true,
                matchers: matchers,
                target: .tunnel(nil)
            )
            viewModel.upsertGlobalTargetRule(newRule, insertAtTop: true)
        }
        viewModel.showBanner("已启用「\(presetName)」，点击顶部「立即应用规则」生效", isError: false)
    }

    private func appendQuickGoogleAPIRule() {
        let rule = TargetSubRule(
            name: "Google / Gemini API（全局走隧道）",
            enabled: true,
            matchers: [
                TargetMatcher(type: .domainSuffix, value: "googleapis.com"),
                TargetMatcher(type: .domainSuffix, value: "generativelanguage.googleapis.com"),
                TargetMatcher(type: .domainSuffix, value: "ai.google.dev")
            ],
            target: .tunnel(nil)
        )
        viewModel.upsertGlobalTargetRule(rule, insertAtTop: true)
        viewModel.showBanner("已添加 Google / Gemini API 全局规则", isError: false)
    }

    private func applyChinaDirectGlobalPreset() {
        let presetName = "中国大陆全量直连（geosite-cn + geoip-cn）"
        let matchers = [
            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
        ]
        if var existing = rules.first(where: {
            $0.matchers.contains { $0.type == .ruleSet && $0.normalizedValue == BuiltInRuleSet.geositeCN.rawValue }
        }) {
            existing.enabled = true
            existing.target = .direct
            existing.matchers = matchers
            viewModel.upsertGlobalTargetRule(existing, insertAtTop: false)
        } else {
            let rule = TargetSubRule(
                name: presetName,
                enabled: true,
                matchers: matchers,
                target: .direct
            )
            viewModel.upsertGlobalTargetRule(rule, insertAtTop: false)
        }
        viewModel.showBanner("已添加全局中国大陆全量直连规则（适合黑名单模式使用）", isError: false)
    }
}
