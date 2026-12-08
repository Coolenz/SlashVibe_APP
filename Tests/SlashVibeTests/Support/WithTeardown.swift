/// Runs `body` and then `teardown` before returning, whether `body` returned or threw: the async counterpart of `defer`, which cannot
/// await. A test's sockets, child processes and directories are gone before the next test starts. It runs in the caller's isolation,
/// so both closures may touch the caller's actor-isolated state.
func withTeardown(
    isolation: isolated (any Actor)? = #isolation,
    _ teardown: () async -> Void,
    _ body: () async throws -> Void
) async throws {
    do {
        try await body()
    } catch {
        await teardown()
        throw error
    }
    await teardown()
}
