import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../remote/screens/lounge_connect_screen.dart';
import '../remote/services/bridge_lounge_transport.dart';
import '../remote/services/remote_transport.dart';

List<SingleChildWidget> buildAppProviders() {
  return [
    Provider<RemoteTransport>(
      create: (_) {
        final transport = BridgeLoungeTransport();
        transport.init();
        return transport;
      },
      dispose: (_, transport) => transport.dispose(),
    ),
  ];
}

Widget buildInitialScreen() =>
    const LoungeConnectScreen(autoConnectLastTv: true);
