import Foundation

enum LLMProvider: String {
    case openai = "openai"
    case anthropic = "anthropic"
    case ollama = "ollama"
}

struct LLMResponse {
    let text: String
    let provider: LLMProvider
    let tokensUsed: Int
}

final class LLMService {
    private let db: ClawdDatabase

    init(db: ClawdDatabase) {
        self.db = db
    }

    var isEnabled: Bool {
        db.getProfile(key: "llm_enabled", default: "off") == "on"
    }

    var provider: LLMProvider {
        LLMProvider(rawValue: db.getProfile(key: "llm_provider", default: "openai")) ?? .openai
    }

    private var apiKey: String {
        db.getProfile(key: "llm_api_key", default: "")
    }

    private var ollamaHost: String {
        let host = db.getProfile(key: "llm_ollama_host", default: "http://localhost:11434")
        return host.isEmpty ? "http://localhost:11434" : host
    }

    private var model: String {
        let m = db.getProfile(key: "llm_model", default: "")
        if !m.isEmpty { return m }
        switch provider {
        case .openai: return "gpt-4o-mini"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .ollama: return "llama3.2"
        }
    }

    // MARK: - Public

    func ask(prompt: String, systemPrompt: String? = nil) async -> LLMResponse? {
        guard isEnabled else { return nil }

        switch provider {
        case .openai:
            return await askOpenAI(prompt: prompt, systemPrompt: systemPrompt)
        case .anthropic:
            return await askAnthropic(prompt: prompt, systemPrompt: systemPrompt)
        case .ollama:
            return await askOllama(prompt: prompt, systemPrompt: systemPrompt)
        }
    }

    // MARK: - OpenAI

    private func askOpenAI(prompt: String, systemPrompt: String?) async -> LLMResponse? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else { return nil }

        var messages: [[String: String]] = []
        if let sys = systemPrompt {
            messages.append(["role": "system", "content": sys])
        }
        messages.append(["role": "user", "content": prompt])

        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": 1024,
            "temperature": 0.7
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = jsonData
        request.timeoutInterval = 30

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return nil
            }
            let usage = json["usage"] as? [String: Any]
            let tokens = (usage?["total_tokens"] as? Int) ?? 0
            return LLMResponse(text: content.trimmingCharacters(in: .whitespacesAndNewlines), provider: .openai, tokensUsed: tokens)
        } catch {
            print("[LLM] OpenAI error: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Anthropic

    private func askAnthropic(prompt: String, systemPrompt: String?) async -> LLMResponse? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { return nil }

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 1024,
            "messages": [["role": "user", "content": prompt]]
        ]
        if let sys = systemPrompt {
            body["system"] = sys
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = jsonData
        request.timeoutInterval = 30

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = json["content"] as? [[String: Any]],
                  let first = content.first,
                  let text = first["text"] as? String else {
                return nil
            }
            let usage = json["usage"] as? [String: Any]
            let inputTokens = (usage?["input_tokens"] as? Int) ?? 0
            let outputTokens = (usage?["output_tokens"] as? Int) ?? 0
            return LLMResponse(text: text.trimmingCharacters(in: .whitespacesAndNewlines), provider: .anthropic, tokensUsed: inputTokens + outputTokens)
        } catch {
            print("[LLM] Anthropic error: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Ollama (local / self-hosted)

    private func askOllama(prompt: String, systemPrompt: String?) async -> LLMResponse? {
        guard let url = URL(string: "\(ollamaHost)/api/generate") else { return nil }

        var fullPrompt = ""
        if let sys = systemPrompt {
            fullPrompt = "System: \(sys)\n\nUser: \(prompt)"
        } else {
            fullPrompt = prompt
        }

        let body: [String: Any] = [
            "model": model,
            "prompt": fullPrompt,
            "stream": false
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData
        request.timeoutInterval = 60

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let response = json["response"] as? String else {
                return nil
            }
            return LLMResponse(text: response.trimmingCharacters(in: .whitespacesAndNewlines), provider: .ollama, tokensUsed: 0)
        } catch {
            print("[LLM] Ollama error: \(error.localizedDescription)")
            return nil
        }
    }
}
