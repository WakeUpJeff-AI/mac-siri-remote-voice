//
//  TranscriptionRequest.swift
//
//  Builds the multipart request for OpenAI's /v1/audio/transcriptions and parses the reply.
//  Request shape follows the terminal demo (upstream VoiceTranscriptionClient): model,
//  response_format, languages[] for gpt-transcribe models (single `language` otherwise, which
//  whisper-1 and the gpt-4o transcribe models accept), optional prompt, file.
//  Only https endpoints are accepted (VoiceSettings.validatedEndpoint).
//
import Foundation

enum TranscriptionRequest {
    enum Failure: Error, Equatable {
        case insecureEndpoint
        case http(status: Int, message: String)
        case badResponse
    }

    static let fileName = "siri-remote.wav"

    /// Text form fields in send order.
    static func fields(model: String, languages: [String], prompt: String) -> [(name: String, value: String)] {
        var out: [(String, String)] = [("model", model), ("response_format", "json")]
        let languages = languages.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        if model.hasPrefix("gpt-transcribe") {
            for language in languages { out.append(("languages[]", language)) }
        } else if languages.count == 1 {
            out.append(("language", languages[0]))
        }
        if !prompt.isEmpty { out.append(("prompt", prompt)) }
        return out
    }

    static func multipartBody(boundary: String, fields: [(name: String, value: String)], wav: Data) -> Data {
        var body = Data()
        func add(_ s: String) { body.append(contentsOf: Array(s.utf8)) }
        for field in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n\(field.value)\r\n")
        }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n"
            + "Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        add("\r\n--\(boundary)--\r\n")
        return body
    }

    /// The full request. Throws `.insecureEndpoint` unless the settings' endpoint is https.
    static func make(settings: VoiceSettings, apiKey: String, wav: Data,
                     boundary: String = "siri-remote-voice-\(UUID().uuidString)",
                     timeout: TimeInterval = 30) throws -> URLRequest {
        guard let url = settings.validatedEndpoint else { throw Failure.insecureEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipartBody(
            boundary: boundary,
            fields: fields(model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines), languages: settings.languages, prompt: settings.prompt),
            wav: wav)
        return request
    }

    /// Parses the response body: the trimmed `text`, or a failure with OpenAI's error message.
    static func parse(status: Int, body: Data) -> Result<String, Failure> {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
                ?? String(decoding: body.prefix(300), as: UTF8.self)
            return .failure(.http(status: status, message: String(message.prefix(300))))
        }
        guard let text = json?["text"] as? String else { return .failure(.badResponse) }
        return .success(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

