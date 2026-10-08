// Production validation, translations and refresh-error classification are extracted
// by run_supabase_error_regression_tests.py. No request or persisted session is used.
import Foundation

// EXTRACTED_ERRORS

private final class SupabaseService {
    // EXTRACTED_VALIDATION
}

extension SupabaseService {
    fileprivate func responseError(status: Int, path: String = "/rest/v1/cancelled_trips", body: String? = nil) -> SupabaseError? {
        let response = HTTPURLResponse(url: URL(string: "https://example.invalid" + path)!,
                                       statusCode: status, httpVersion: nil, headerFields: nil)!
        do {
            try validate(response, data: body.map { Data($0.utf8) })
            return nil
        } catch let error as SupabaseError {
            return error
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
    }

    fileprivate func invalidatesSession(_ error: Error) -> Bool {
        shouldInvalidateSessionOnRefreshError(error)
    }
}

private enum Checks { static var count = 0 }

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    Checks.count += 1
    precondition(condition(), message)
}

@main
struct SupabaseErrorRegressionTests {
    static func main() {
        let service = SupabaseService()

        require(service.responseError(status: 201, body: #"{"message":"saved"}"#) == nil,
                "Successful JSON responses are unaffected")
        require(service.responseError(status: 204) == nil, "Successful empty responses are unaffected")

        let foreignKey = service.responseError(status: 409, body: #"{"code":"23503","message":"insert or update on table cancelled_trips violates foreign key constraint cancelled_trips_network_id_fkey","details":"Key (network_id)=(network-640) is not present in table networks."}"#)!
        guard case .apiError(let status, let code, let raw, let details) = foreignKey else {
            preconditionFailure("A network_id constraint must remain a database error")
        }
        require(status == 409 && code == "23503", "The HTTP and PostgreSQL codes survive validation")
        require(raw?.contains("network_id_fkey") == true, "The original database message survives validation")
        require(details?.contains("network-640") == true, "The database details survive validation")
        require(foreignKey.localizedDescription.contains("données liées"), "A foreign key failure describes a data reference issue")
        require(foreignKey.localizedDescription.contains("23503"), "The displayed message includes a useful diagnostic code")
        require(!foreignKey.localizedDescription.contains("connexion"), "A network_id constraint never means offline")
        require(!foreignKey.localizedDescription.contains("network-640"), "Raw database details are not displayed")
        require(!service.invalidatesSession(foreignKey), "A data failure never invalidates a user session")

        let conflict = service.responseError(status: 409, body: #"{"code":"23505","message":"duplicate key value violates unique constraint cancelled_trips_trip_id_network_id_cancelled_date_key","details":"Key (trip_id, network_id)=(24142, test) already exists."}"#)!
        require(conflict.localizedDescription.contains("conflit"), "Duplicate cancellations describe the data conflict")
        require(!conflict.localizedDescription.contains("email"), "A duplicate cancellation is not an existing email account")
        require(!conflict.localizedDescription.contains("connexion"), "A network-scoped duplicate is not an internet error")
        require(conflict.httpStatusCode == 409, "HTTP status remains inspectable for API errors")

        let permission = service.responseError(status: 403, path: "/rest/v1/rpc/admin_set_trip_cancelled",
                                               body: #"{"code":"42501","message":"permission denied for network_id","details":null}"#)!
        require(permission.localizedDescription.contains("droits nécessaires"), "RLS and permission errors describe the missing rights")
        require(permission.httpStatusCode == 403, "HTTP status inspection supports existing authorization callers")
        require(!service.invalidatesSession(permission), "Refused admin rights do not discard a valid session")

        let expired = service.responseError(status: 401, body: #"{"code":"PGRST301","message":"JWT expired"}"#)!
        require(expired.localizedDescription.contains("session a expiré"), "REST JWT errors ask for a new session")
        require(!expired.localizedDescription.contains("code a expiré"), "A JWT is not translated as an email OTP")

        let badData = service.responseError(status: 400, body: #"{"code":"23514","message":"new row violates check constraint cancelled_trips_network_id_check"}"#)!
        require(badData.localizedDescription.contains("incomplètes ou invalides"), "Check constraints explain invalid input")
        require(!badData.localizedDescription.contains("connexion"), "Network-named check constraints do not claim offline")

        let unknown = service.responseError(status: 400, path: "/functions/v1/manual-action",
                                            body: #"{"code":"CUSTOM_FAILURE","message":"database connection failed for network_id","details":"private diagnostic data"}"#)!
        require(unknown.localizedDescription.contains("serveur"), "Unknown server failures remain server failures")
        require(unknown.localizedDescription.contains("CUSTOM_FAILURE"), "Unknown codes remain available for diagnosis")
        require(!unknown.localizedDescription.contains("connexion"), "Server connection wording is not the device's connectivity")
        require(!unknown.localizedDescription.contains("private diagnostic data"), "Unknown response details are never shown")

        let malformedCode = service.responseError(status: 400, body: #"{"code":"raw SQL or private value","message":"internal detail"}"#)!
        require(malformedCode.localizedDescription.contains("HTTP 400"), "Malformed codes still retain an HTTP reference")
        require(!malformedCode.localizedDescription.contains("raw SQL"), "Arbitrary code fields are not exposed")

        let fallback = service.responseError(status: 404, body: "<html>Missing</html>")!
        guard case .httpError(404) = fallback else { preconditionFailure("Non-JSON HTTP pattern matching remains compatible") }
        require(fallback.httpStatusCode == 404, "Legacy HTTP errors support the same status property")
        require(fallback.localizedDescription.contains("introuvables"), "Bodyless errors also receive an accurate message")
        let unavailable = service.responseError(status: 503, body: #"{"message":"upstream connection unavailable"}"#)!
        require(unavailable.localizedDescription.contains("serveur est temporairement indisponible"), "Server outages are identified accurately")
        require(!service.invalidatesSession(unavailable), "A server outage never invalidates a session")
        let rateLimit = service.responseError(status: 429, body: #"{"message":"Too many requests"}"#)!
        require(rateLimit.localizedDescription.contains("Trop de requêtes"), "REST throttling asks for a later retry")

        let login = service.responseError(status: 400, path: "/auth/v1/token",
                                          body: #"{"error_code":"invalid_credentials","message":"Invalid login credentials"}"#)!
        guard case .authError = login else { preconditionFailure("Login failures retain their auth error type") }
        require(login.localizedDescription == "Email ou mot de passe incorrect.", "Login translations remain unchanged")
        let signup = service.responseError(status: 422, path: "/auth/v1/signup",
                                           body: #"{"msg":"User already registered"}"#)!
        require(signup.localizedDescription == "Un compte existe déjà avec cette adresse email.", "Signup translations remain unchanged")
        let refresh = service.responseError(status: 400, path: "/auth/v1/token",
                                            body: #"{"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token: Refresh Token Not Found"}"#)!
        require(service.invalidatesSession(refresh), "A permanently invalid refresh token still invalidates the session")
        let reused = service.responseError(status: 400, path: "/auth/v1/token?grant_type=refresh_token",
                                           body: #"{"error_code":"refresh_token_already_used","msg":"Invalid Refresh Token: Already Used"}"#)!
        require(service.invalidatesSession(reused), "Reused refresh tokens are recognized by their stable error code")
        require(reused.localizedDescription.contains("session a expiré"), "A reused refresh token is not presented as an email OTP")
        require(!reused.localizedDescription.contains("code reçu"), "Refresh rejection does not ask for an email code")
        let refreshLimit = service.responseError(status: 429, path: "/auth/v1/token?grant_type=refresh_token",
                                                body: #"{"error_code":"over_request_rate_limit","message":"Too many requests"}"#)!
        require(!service.invalidatesSession(refreshLimit), "Structured auth rate limits never invalidate the session")
        let refreshOutage = service.responseError(status: 503, path: "/auth/v1/token?grant_type=refresh_token",
                                                 body: #"{"error_code":"unexpected_failure","message":"Internal server error"}"#)!
        require(!service.invalidatesSession(refreshOutage), "Structured refresh outages preserve the session")
        let authTransient = service.responseError(status: 503, path: "/auth/v1/token",
                                                  body: #"{"message":"network unavailable"}"#)!
        require(!service.invalidatesSession(authTransient), "An auth network failure retains its existing retry behavior")
        require(!service.invalidatesSession(SupabaseError.httpError(503)), "Bodyless auth outages retain the session")
        require(!service.invalidatesSession(SupabaseError.httpError(429)), "Bodyless auth rate limits retain the session")
        require(service.invalidatesSession(SupabaseError.httpError(401)), "Bodyless refused refresh remains permanent")
        require(!service.invalidatesSession(URLError(.notConnectedToInternet)), "Transport failures never discard sessions")

        print("Supabase error regression tests passed: \(Checks.count) assertions")
    }
}
