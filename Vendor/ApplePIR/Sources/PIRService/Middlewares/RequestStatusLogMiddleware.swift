// Still addition: one line per request with method, path and response status.
// Headers, bodies, query strings and tokens are never logged.

import Hummingbird

struct RequestStatusLogMiddleware<Context: RequestContext>: RouterMiddleware {
    func handle(_ input: Request, context: Context,
                next: (Request, Context) async throws -> Response) async throws -> Response
    {
        let route = "\(input.method) \(input.uri.path)"
        do {
            let response = try await next(input, context)
            context.logger.info("\(route) -> \(response.status.code)")
            return response
        } catch let error as HTTPError {
            context.logger.warning("\(route) -> \(error.status.code) \(error.body ?? "")")
            throw error
        } catch {
            context.logger.error("\(route) -> error \(String(describing: type(of: error))): \(error.localizedDescription)")
            throw error
        }
    }
}
