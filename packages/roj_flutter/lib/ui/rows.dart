import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'kit.dart';
import 'sw_image.dart';

// Rows, confirm sheet and avatar shared by the shopping app's Profile and the Rider app's Profile (moved from
// apps/mobile/lib/features/profile unchanged).

/// A hairline-bordered card group of rows (same look as the Profile list).
class RowGroup extends StatelessWidget {
  const RowGroup({super.key, required this.children, this.margin = EdgeInsets.zero});
  final List<Widget> children;
  final EdgeInsets margin;
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: context.sw.surface,
        borderRadius: BorderRadius.circular(SwRadius.md),
        border: Border.all(color: context.sw.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) const Hairline(indent: 56), children[i]],
        ],
      ),
    );
  }
}

/// The one row style used on Profile and every sub-page: icon, label (+ optional subtitle), trailing, chevron.
class ProfileRow extends StatelessWidget {
  const ProfileRow({super.key, required this.icon, required this.label, this.onTap, this.subtitle, this.trailing, this.chevron = true, this.danger = false});
  final IconData icon;
  final String label;
  final String? subtitle;
  final FutureOr<void> Function()? onTap;
  final Widget? trailing;
  final bool chevron, danger;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: SwSpace.s3),
        child: Row(
          children: [
            const SizedBox(width: SwSpace.s4),
            Icon(icon, size: 20, color: danger ? c.danger : c.ink),
            const SizedBox(width: SwSpace.s4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: context.type.bodyM.copyWith(color: danger ? c.danger : c.ink)),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: context.type.caption.copyWith(color: c.muted),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            ?trailing,
            if (chevron && onTap != null)
              Padding(
                padding: const EdgeInsets.only(left: SwSpace.s2),
                child: Icon(Ic.chevronRight, size: 18, color: c.subtle),
              ),
            const SizedBox(width: SwSpace.s4),
          ],
        ),
      ),
    );
    if (onTap == null) return Semantics(label: label, child: row);
    return PressableLink(onTap: onTap, loaderOverlay: false, scale: false, semanticLabel: label, child: row);
  }
}

/// Skeleton of a [RowGroup] with [count] rows (icon, two lines).
class RowGroupSkeleton extends StatelessWidget {
  const RowGroupSkeleton({super.key, this.count = 4, this.padding = const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, 0)});
  final int count;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Padding(
      padding: padding,
      child: Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(SwRadius.md),
          border: Border.all(color: c.hairline),
        ),
        child: Column(
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const Hairline(indent: 56),
              const SizedBox(
                height: 64,
                child: Row(
                  children: [
                    SizedBox(width: SwSpace.s4),
                    SkeletonBox(width: 20, height: 20, radius: 6),
                    SizedBox(width: SwSpace.s4),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonLine(width: 140, height: 12),
                          SizedBox(height: SwSpace.s2),
                          SkeletonLine(width: 90, height: 10),
                        ],
                      ),
                    ),
                    SizedBox(width: SwSpace.s4),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Confirm dialog in the app's style; resolves true when confirmed.
Future<bool> confirmSw(BuildContext context, {required String title, String? body, required String confirm, String? cancel, bool danger = false}) async {
  final s = context.s;
  final ok = await showSwSheet<bool>(
    context,
    title: title,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s5 + MediaQuery.paddingOf(ctx).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (body != null)
            Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s5),
              child: Text(body, style: ctx.type.bodyM.copyWith(color: ctx.sw.muted)),
            ),
          SwButton(
            label: confirm,
            large: true,
            expand: true,
            variant: danger ? SwButtonVariant.danger : SwButtonVariant.primary,
            onPressed: () => Navigator.pop(ctx, true),
          ),
          const SizedBox(height: SwSpace.s2),
          SwButton(label: cancel ?? s('common.cancel'), large: true, expand: true, variant: SwButtonVariant.ghost, onPressed: () => Navigator.pop(ctx, false)),
        ],
      ),
    ),
  );
  return ok == true;
}

/// Initials for an avatar placeholder ("Neema Mushi" → "NM").
String initialsOf(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? 'SW' : parts.map((p) => p.characters.first).take(2).join().toUpperCase();
}

/// Avatar photo, or initials on ink.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.user, this.size = 96, this.border = 4, this.overlay});
  final Json? user;
  final double size, border;
  final Widget? overlay;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final name = user?.str('displayName', user?.str('name') ?? '') ?? '';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: c.ink,
        border: border > 0 ? Border.all(color: c.canvas, width: border) : null,
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (user?.obj('avatar') != null)
            SwImage(user!.obj('avatar'), aspectRatio: null, radius: 0)
          else
            Center(
              child: Text(
                initialsOf(name),
                style: context.type.displayS.copyWith(color: c.onInk, fontSize: size * 0.32),
              ),
            ),
          ?overlay,
        ],
      ),
    );
  }
}
