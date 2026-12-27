import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../workspace_controls.dart';
import 'ios_swipe_actions.dart';
import 'ios_tokens.dart';

/// The same action backs the context menu and the swipe button. Its callback
/// belongs to the displayed host's profile or Vault, including protocol views.
class IosHostFavoriteAction extends WorkspaceAction {
  IosHostFavoriteAction(
    BuildContext context,
    HostRecord host,
    this.onToggle, {
    super.enabled,
  }) : hostId = host.id,
       super(
         'host-favorite-${host.id}',
         host.isFavorite ? context.l10n.removeFavorite : context.l10n.favorite,
         host.isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
         onToggle,
       );

  final String hostId;
  final VoidCallback onToggle;

  IosSwipeAction swipe(BuildContext context) => IosSwipeAction(
    key: ValueKey('ios_host_swipe_favorite_$hostId'),
    label: label,
    icon: icon,
    color: IosColors.of(context).orange,
    onTap: onToggle,
  );

  Widget wrapCard(
    BuildContext context, {
    required ShapeBorder shape,
    required Widget child,
  }) => ClipPath(
    clipper: ShapeBorderClipper(shape: shape),
    child: IosSwipeActionCell(
      key: ValueKey(id),
      enabled: enabled,
      leading: [swipe(context)],
      child: child,
    ),
  );
}

Widget iosHostFavoriteMark(BuildContext context, HostRecord host) => Icon(
  Icons.star_rounded,
  key: ValueKey('ios_host_favorite_${host.id}'),
  color: IosColors.of(context).orange,
  size: 17,
  semanticLabel: context.l10n.favorite,
);
