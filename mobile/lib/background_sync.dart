import 'package:flutter/widgets.dart';
import 'companion_service.dart';
import 'sync_service.dart';
import 'models.dart';

Future<void> runBackgroundSync() async {
  WidgetsFlutterBinding.ensureInitialized();
  var retry = false;
  try {
    final state = await SyncManager.loadLocalState();
    await CompanionService.applyPendingActions(state);
    final edit = await CompanionService.channel.invokeMethod<bool>('isWidgetEdit') ?? false;
    if (state.allowsSync(edit ? SyncTrigger.edit : SyncTrigger.periodic)) {
      retry = !(await SyncManager.sync(state)).success;
    }
    await CompanionService.update(state);
  } finally {
    await CompanionService.channel.invokeMethod<void>('backgroundComplete', retry);
  }
}
