import 'supabase_client.dart';

/// Thin seam between repositories/services and the raw Supabase client —
/// introduced so a future test can inject a fake implementation with zero
/// Supabase bootstrapping, without every existing `sb.rpc(...)` call site
/// needing to change at once (see architecture-audit-2026-12-17.md §6.1).
/// New or already-being-touched code should prefer this over importing
/// supabase_client.dart directly; migrating the rest of the app's ~176
/// existing call sites is tracked separately, not done in one pass.
abstract class RpcGateway {
  Future<dynamic> rpc(String fn, {Map<String, dynamic>? params});
}

class SupabaseRpcGateway implements RpcGateway {
  const SupabaseRpcGateway();

  @override
  Future<dynamic> rpc(String fn, {Map<String, dynamic>? params}) {
    return sb.rpc(fn, params: params);
  }
}

/// Default instance for call sites that take `RpcGateway` as an optional
/// constructor/parameter default rather than requiring full DI wiring.
const RpcGateway defaultRpcGateway = SupabaseRpcGateway();
