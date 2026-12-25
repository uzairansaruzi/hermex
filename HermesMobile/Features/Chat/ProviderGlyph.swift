import SwiftUI
import UIKit

enum ProviderGlyphKind: String, CaseIterable, Sendable {
    case actual
    case alibaba
    case anthropic
    case arcee
    case cloudflare
    case commandCode = "commandcode"
    case deepInfra = "deepinfra"
    case deepSeek = "deepseek"
    case fireworks
    case gmi
    case google
    case kiloCode = "kilocode"
    case lmStudio = "lmstudio"
    case meta
    case microsoft
    case miniMax = "minimax"
    case mistral
    case moonshot
    case nebius
    case nous
    case novita
    case nvidia
    case ollama
    case openAI = "openai"
    case openCode = "opencode"
    case openRouter = "openrouter"
    case ramp
    case stepFun = "stepfun"
    case upstage
    case xAI = "xai"
    case xiaomi
    case zhipu

    static func resolve(providerID: String?) -> ProviderGlyphKind? {
        guard let providerID else { return nil }
        let normalized = providerID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter(\.isLetter)

        return ProviderGlyphKind(rawValue: normalized)
            ?? aliases[normalized]
            ?? familyPrefixes.first { normalized.hasPrefix($0.prefix) }?.kind
    }

    private static let aliases: [String: ProviderGlyphKind] = [
        "actualcomputer": .actual,
        "theactualcomputercompany": .actual,
        "aliyun": .alibaba,
        "dashscope": .alibaba,
        "arceeai": .arcee,
        "cloudflareai": .cloudflare,
        "cloudflareaigateway": .cloudflare,
        "aigateway": .cloudflare,
        "cfgateway": .cloudflare,
        "command": .commandCode,
        "fireworksai": .fireworks,
        "gmicloud": .gmi,
        "vertex": .google,
        "vertexai": .google,
        "kilo": .kiloCode,
        "elementlabs": .lmStudio,
        "metallama": .meta,
        "llama": .meta,
        "github": .microsoft,
        "githubcopilot": .microsoft,
        "githubmodels": .microsoft,
        "nousportal": .nous,
        "nousresearch": .nous,
        "novitaai": .novita,
        "nim": .nvidia,
        "nemotron": .nvidia,
        "codex": .openAI,
        "chatgpt": .openAI,
        "ramprouter": .ramp,
        "router": .ramp,
        "step": .stepFun,
        "grok": .xAI,
        "xiaomimimo": .xiaomi,
        "mimo": .xiaomi,
        "zai": .zhipu,
        "glm": .zhipu,
        "zhipuai": .zhipu,
    ]

    private static let familyPrefixes: [(prefix: String, kind: ProviderGlyphKind)] = [
        ("alibaba", .alibaba),
        ("qwen", .alibaba),
        ("anthropic", .anthropic),
        ("claude", .anthropic),
        ("azure", .microsoft),
        ("copilot", .microsoft),
        ("deepseek", .deepSeek),
        ("gemini", .google),
        ("google", .google),
        ("kimi", .moonshot),
        ("moonshot", .moonshot),
        ("minimax", .miniMax),
        ("mistral", .mistral),
        ("nebius", .nebius),
        ("nvidia", .nvidia),
        ("ollama", .ollama),
        ("openai", .openAI),
        ("opencode", .openCode),
        ("xai", .xAI),
    ]

    var isPrimaryCatalog: Bool {
        self == .anthropic || self == .openAI
    }

    var usesOriginalColors: Bool {
        switch self {
        case .alibaba, .gmi, .lmStudio, .mistral, .moonshot, .nous, .nvidia, .stepFun, .xiaomi:
            return true
        default:
            return false
        }
    }
}

struct ProviderGlyph: View {
    let providerID: String?

    @ViewBuilder
    var body: some View {
        if let kind = ProviderGlyphKind.resolve(providerID: providerID),
           let image = ProviderGlyphImageStore.image(for: kind) {
            Image(uiImage: image)
                .resizable()
                .renderingMode(kind.usesOriginalColors ? .original : .template)
                .scaledToFit()
                .accessibilityHidden(true)
        }
    }
}

enum ProviderGlyphImageStore {
    static func image(for kind: ProviderGlyphKind) -> UIImage? {
        images[kind]
    }

    private static let images: [ProviderGlyphKind: UIImage] = {
        guard let bundle = Bundle.providerLogos else { return [:] }

        return Dictionary(uniqueKeysWithValues: ProviderGlyphKind.allCases.compactMap { kind in
            guard
                let url = bundle.url(forResource: kind.rawValue, withExtension: "png"),
                let image = UIImage(contentsOfFile: url.path)
            else {
                return nil
            }
            return (kind, image)
        })
    }()
}

private extension Bundle {
    static let providerLogos: Bundle? = {
        guard let url = Bundle.main.url(forResource: "ProviderLogos", withExtension: "bundle") else {
            return nil
        }
        return Bundle(url: url)
    }()
}
