import 'package:flutter/foundation.dart';

import '../api/api_client.dart';

/// Only the session surface needed by each instance administration feature.
/// A page request also tracks its own generation so a newer page wins even
/// if the account and roles have stayed the same.
mixin AdminSession on ChangeNotifier {
  ApiClient? get api;
  bool get isInstanceAdmin;
  bool canInstance(String capability);
  String friendlyError(Object error);

  Object _scope = Object();

  /// Capture this before notifying listeners or starting a mutation. A
  /// delayed response must not publish a token, notice or error to the next
  /// signed-in administrator, or clear that administrator's busy state.
  @protected
  Object get adminScope => _scope;

  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    _scope = Object();
  }
}
