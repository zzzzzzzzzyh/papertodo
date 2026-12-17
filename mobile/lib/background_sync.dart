import 'package:flutter/widgets.dart';
import 'companion_service.dart';
import 'sync_service.dart';
import 'models.dart';

Future<void> runBackgroundSync() async {
  WidgetsFlutterBinding.ensureInitialized();
  var retry = false;
  var result = 'failed';
  try {
    final state = await SyncManager.loadLocalState();
    await CompanionService.applyPendingActions(state);
    final edit = await CompanionService.channel.invokeMethod<bool>('isWidgetEdit') ?? false;
    final refresh = await CompanionService.channel.invokeMethod<bool>('isWidgetRefresh') ?? false;
    if (state.allowsSync(refresh ? SyncTrigger.manual : edit ? SyncTrigger.edit : SyncTrigger.periodic)) {
      retry = !(await SyncManager.sync(state)).success;
      result = retry ? 'syncFailed' : 'synced';
    } else {
      result = 'local';
    }
    await CompanionService.update(state);
  } catch (_) {
    retry = true;
    result = 'failed';
  } finally {
    await CompanionService.channel.invokeMethod<void>('backgroundComplete', {
      'retry': retry,
      'result': result,
    });
  }
}
