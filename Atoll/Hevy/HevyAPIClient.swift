import Foundation

public enum HevyAPIError: LocalizedError, Sendable {
    case missingAPIKey
    case invalidURL
    case unauthorized
    case rateLimited
    case networkUnavailable(String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your Hevy API key in Settings to sync routines and workouts."
        case .invalidURL:
            return "Invalid Hevy API request URL."
        case .unauthorized:
            return "Hevy API key was rejected (401). Check your key in Settings."
        case .rateLimited:
            return "Hevy API rate limit reached. Try again shortly."
        case .networkUnavailable(let detail):
            return "Offline or unreachable: \(detail)"
        case .httpError(let status, let message):
            return "Hevy API error (\(status)): \(message)"
        case .decodingError(let detail):
            return "Could not decode Hevy response: \(detail)"
        }
    }
}

/// Native URLSession client for the official Hevy Public API v1 (`https://api.hevyapp.com`).
public final class HevyAPIClient: Sendable {
    private let baseURL: URL
    private let session: URLSession

    public init(
        baseURL: URL = URL(string: "https://api.hevyapp.com")!,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Routines (GET /v1/routines)

    public func fetchAllRoutines(apiKey: String, maxPages: Int = 10) async throws -> [HevyRoutineDTO] {
        var page = 1
        var all: [HevyRoutineDTO] = []

        while page <= maxPages {
            let response: HevyRoutinesResponse = try await get(
                path: "/v1/routines",
                queryItems: [
                    URLQueryItem(name: "page", value: "\(page)"),
                    URLQueryItem(name: "pageSize", value: "10")
                ],
                apiKey: apiKey
            )
            all.append(contentsOf: response.routines)
            if page >= response.pageCount || response.routines.isEmpty {
                break
            }
            page += 1
        }
        return all
    }

    // MARK: - Exercise Templates (GET /v1/exercise_templates)

    public func fetchAllExerciseTemplates(apiKey: String, maxPages: Int = 15) async throws -> [HevyExerciseTemplateDTO] {
        var page = 1
        var all: [HevyExerciseTemplateDTO] = []

        while page <= maxPages {
            let response: HevyExerciseTemplatesResponse = try await get(
                path: "/v1/exercise_templates",
                queryItems: [
                    URLQueryItem(name: "page", value: "\(page)"),
                    URLQueryItem(name: "pageSize", value: "100")
                ],
                apiKey: apiKey
            )
            all.append(contentsOf: response.exerciseTemplates)
            if page >= response.pageCount || response.exerciseTemplates.isEmpty {
                break
            }
            page += 1
        }
        return all
    }

    // MARK: - Exercise History (GET /v1/exercise_history/{exerciseTemplateId})

    public func fetchLatestPerformance(
        exerciseTemplateID: String,
        apiKey: String
    ) async throws -> [PreviousSetPerformance] {
        let encodedID = exerciseTemplateID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? exerciseTemplateID
        let response: HevyExerciseHistoryResponse = try await get(
            path: "/v1/exercise_history/\(encodedID)",
            queryItems: [],
            apiKey: apiKey
        )

        // Group entries from the most recent workout_id (entries are returned newest-first by Hevy).
        guard let latestWorkoutID = response.exerciseHistory.first?.workoutID else {
            return response.exerciseHistory.prefix(6).map {
                PreviousSetPerformance(weightKg: $0.weightKg, reps: $0.reps)
            }
        }

        let latestSets = response.exerciseHistory.filter { $0.workoutID == latestWorkoutID }
        return latestSets.map {
            PreviousSetPerformance(weightKg: $0.weightKg, reps: $0.reps)
        }
    }

    // MARK: - Upload Completed Workout (POST /v1/workouts)

    public func createWorkout(
        _ payload: HevyPostWorkoutRequest,
        apiKey: String
    ) async throws -> String {
        let url = baseURL.appendingPathComponent("/v1/workouts")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let encoder = JSONEncoder()
        request.httpBody = try encoder.encode(payload)

        let data = try await execute(request)
        if let decoded = try? JSONDecoder().decode(HevyPostWorkoutResponse.self, from: data) {
            return decoded.resolvedID
        }
        return "hevy-uploaded"
    }

    // MARK: - Low-Level HTTP

    private func get<T: Decodable>(
        path: String,
        queryItems: [URLQueryItem],
        apiKey: String
    ) async throws -> T {
        guard !apiKey.isEmpty else { throw HevyAPIError.missingAPIKey }
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw HevyAPIError.invalidURL
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw HevyAPIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data = try await execute(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw HevyAPIError.decodingError(error.localizedDescription)
        }
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HevyAPIError.networkUnavailable(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw HevyAPIError.networkUnavailable("Invalid server response.")
        }

        switch http.statusCode {
        case 200...299:
            return data
        case 401, 403:
            throw HevyAPIError.unauthorized
        case 429:
            throw HevyAPIError.rateLimited
        default:
            let bodyText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw HevyAPIError.httpError(statusCode: http.statusCode, message: String(bodyText.prefix(200)))
        }
    }
}
