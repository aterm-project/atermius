// The HTTP routes of joining a colleague's directly connected terminal
// (`terminal_join_v1`, protocol/TERMINAL-COLLABORATION.md "Protocol v3").
import '../api/api_client.dart';
import '../ssh/cloud_ssh.dart';

const terminalJoinCapability = 'terminal_join_v1';

class TerminalJoinApi implements SharedJoinApi {
  TerminalJoinApi(this.api, this.vaultId);

  final ApiClient api;
  final String vaultId;

  String get _vault => '/api/v1/vaults/${Uri.encodeComponent(vaultId)}';
  String _offer(String session) =>
      '$_vault/terminal-offers/${Uri.encodeComponent(session)}';
  String _room(String session) =>
      '$_vault/terminal-sessions/${Uri.encodeComponent(session)}';

  Future<Map<String, dynamic>> putOffers(
    String clientId,
    List<Map<String, Object?>> sessions,
  ) => api.put('$_vault/terminal-offers', {
    'client_id': clientId,
    'sessions': sessions,
  });

  /// The direct sessions of other members.
  Future<List<CloudSshJoinable>> joinable() async {
    final response = await api.get('$_vault/terminal-offers');
    return [
      for (final item in response['sessions'] as List)
        CloudSshJoinable.fromJson(
          Map<String, dynamic>.from(item as Map),
          direct: true,
        ),
    ];
  }

  @override
  Future<({String id, DateTime expiresAt})> requestJoin(
    String sessionId,
  ) async {
    final response = await api.post('${_offer(sessionId)}/join-requests', {});
    return (
      id: response['request_id'] as String,
      expiresAt: DateTime.parse(response['expires_at'] as String),
    );
  }

  @override
  Future<CloudSshJoinStatus> joinStatus(
    String sessionId,
    String requestId,
  ) async {
    final response = await api.get(
      '${_offer(sessionId)}/join-requests/$requestId',
    );
    return switch (response['status']) {
      'pending' => CloudSshJoinStatus.pending,
      'approved' => CloudSshJoinStatus.approved,
      'denied' => CloudSshJoinStatus.denied,
      _ => CloudSshJoinStatus.expired,
    };
  }

  @override
  Future<void> withdrawJoin(String sessionId, String requestId) =>
      api.delete('${_offer(sessionId)}/join-requests/$requestId');

  Future<void> denyJoin(String sessionId, String requestId) =>
      api.post('${_offer(sessionId)}/join-requests/$requestId/deny', {});

  Future<void> addObserver(String sessionId, Map<String, Object?> body) =>
      api.post('${_room(sessionId)}/observers', body);

  Future<String> requestControl(String sessionId) async {
    final response = await api.post('${_room(sessionId)}/control-requests', {});
    return response['request_id'] as String;
  }

  Future<void> denyControl(String sessionId, String requestId) =>
      api.post('${_room(sessionId)}/control-requests/$requestId/deny', {});
}
