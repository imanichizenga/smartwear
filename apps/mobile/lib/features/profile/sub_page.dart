import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

export 'package:roj_flutter/ui/rows.dart';

/// Shared chrome for every Profile sub-page: back button + serif title, optional actions and a bottom bar.
class SubPage extends ConsumerWidget {
  const SubPage({super.key, required this.title, required this.body, this.actions, this.bottom});
  final String title;
  final Widget body;
  final List<Widget>? actions;
  final Widget? bottom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: ref.s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/profile')),
        title: Text(title, style: context.type.displayS),
        actions: [...?actions, const SizedBox(width: SwSpace.s2)],
      ),
      body: body,
      bottomNavigationBar: bottom,
    );
  }
}

/// AsyncValue → layout-faithful skeleton / offline-or-server error with retry / empty state / content,
/// with pull-to-refresh that keeps the current content on screen (no skeleton flash).
class AsyncBody<T> extends StatelessWidget {
  const AsyncBody({super.key, required this.value, required this.skeleton, required this.onRefresh, required this.builder, this.isEmpty, this.empty, this.padding = const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, SwSpace.s10)});
  final AsyncValue<T> value;
  final Widget skeleton;
  final Future<void> Function() onRefresh;
  final List<Widget> Function(BuildContext context, T data) builder;
  final bool Function(T data)? isEmpty;
  final Widget? empty;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return value.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => skeleton,
      error: (e, _) => _Refreshable(onRefresh: onRefresh, child: Center(child: LoadError(error: e, onRetry: () => unawaited(onRefresh())))),
      data: (d) {
        if (isEmpty?.call(d) == true && empty != null) return _Refreshable(onRefresh: onRefresh, child: Center(child: empty));
        return SwRefresh(
          onRefresh: onRefresh,
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: padding.copyWith(bottom: padding.bottom + context.bottomInset), children: builder(context, d)),
        );
      },
    );
  }
}

/// Pull-to-refresh around a non-scrolling state (empty / error), so it can be refreshed too.
class _Refreshable extends StatelessWidget {
  const _Refreshable({required this.onRefresh, required this.child});
  final Future<void> Function() onRefresh;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return SwRefresh(
      onRefresh: onRefresh,
      child: LayoutBuilder(builder: (context, box) => SingleChildScrollView(physics: const AlwaysScrollableScrollPhysics(), child: ConstrainedBox(constraints: BoxConstraints(minHeight: box.maxHeight), child: child))),
    );
  }
}

/// "Something failed" toast that says "offline" when it was the connection.
void toastError(BuildContext context, Object e) {
  if (!context.mounted) return;
  final s = context.s;
  showSwToast(context, e is ApiException ? (e.isNetwork ? s('common.offlineAction') : e.message) : s('common.error.body'), error: true);
}
