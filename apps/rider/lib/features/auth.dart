import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:roj_flutter/brand/brand.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/legal.dart';

import '../state/app_state.dart';

/// The support phone from Admin → Settings → Rider app (falls back to the store contact).
String? supportPhone(WidgetRef ref) {
  final p = ref.read(riderAppConfigProvider).strN('supportPhone');
  if (p != null && p.isNotEmpty) return p;
  return ref.read(configProvider).value?.obj('contact')?.strN('phone');
}

Future<void> callSupport(BuildContext context, WidgetRef ref) async {
  final p = supportPhone(ref);
  if (p == null) {
    showSwToast(context, ref.s('common.notConfigured'), error: true);
    return;
  }
  await launchUrl(Uri(scheme: 'tel', path: p));
}

/// The rider logo badge at the top of the sign-in pages (the brand sticker, as on the app icon).
class _RiderMark extends ConsumerWidget {
  const _RiderMark();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(SwRadius.sm),
          child: Container(
            color: Colors.black,
            width: 44,
            height: 44,
            padding: const EdgeInsets.all(4),
            child: Image.asset(RojAssets.logo, fit: BoxFit.contain),
          ),
        ),
        const SizedBox(width: SwSpace.s3),
        Flexible(
          child: Text(caps(ref.s('rapp.name')), style: context.type.label.copyWith(color: c.muted, letterSpacing: 1.6)),
        ),
      ],
    );
  }
}

/// Phone: +255 prefilled, live formatting, Send code. Riders sign in with the number the team registered.
class RiderPhoneScreen extends ConsumerStatefulWidget {
  const RiderPhoneScreen({super.key, this.initialPhone});
  final String? initialPhone;
  @override
  ConsumerState<RiderPhoneScreen> createState() => _RiderPhoneScreenState();
}

class _RiderPhoneScreenState extends ConsumerState<RiderPhoneScreen> {
  final _ctrl = TextEditingController();
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    final p = widget.initialPhone?.replaceAll(RegExp(r'\D'), '') ?? '';
    final local = p.length > 9 ? p.substring(p.length - 9) : p;
    if (local.isNotEmpty) _ctrl.value = TzPhoneFormatter().formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: local));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String get _dial => ref.read(configProvider).value?.obj('auth')?.str('defaultDialCode', '+255') ?? '+255';
  String get _digits => _ctrl.text.replaceAll(RegExp(r'\D'), '').replaceFirst(RegExp(r'^0'), '');
  bool get _valid => _digits.length == 9;

  Future<void> _send() async {
    if (_sending) return;
    if (!_valid) return setState(() => _error = ref.s('auth.phone.invalid'));
    final phone = '$_dial$_digits';
    setState(() => _sending = true);
    try {
      await ref.read(sessionProvider.notifier).requestOtp(phone);
      if (mounted) context.push('/sign-in/otp?phone=${Uri.encodeComponent(phone)}');
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.isNetwork ? ref.s('common.offlineAction') : e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s6, SwSpace.s6, SwSpace.s6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _RiderMark(),
              const SizedBox(height: SwSpace.s10),
              Text(s('rapp.signIn.title'), style: context.type.displayL),
              const SizedBox(height: SwSpace.s2),
              Text(s('rapp.signIn.subtitle'), style: context.type.bodyM.copyWith(color: context.sw.muted)),
              const SizedBox(height: SwSpace.s8),
              SwTextField(
                controller: _ctrl,
                autofocus: true,
                hint: s('auth.phone.placeholder'),
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumberNational],
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10), TzPhoneFormatter()],
                prefix: Padding(
                  padding: const EdgeInsets.only(left: SwSpace.s4, right: SwSpace.s2),
                  child: Align(
                    widthFactor: 1,
                    child: Text('TZ  $_dial', style: context.type.bodyM.copyWith(fontWeight: FontWeight.w600)),
                  ),
                ),
                error: _error,
                onChanged: (_) => setState(() => _error = null),
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
              ),
              const Spacer(),
              SwButton(label: s('auth.phone.send'), large: true, expand: true, onPressed: _valid && !_sending ? _send : null),
              const SizedBox(height: SwSpace.s3),
              const LegalConsentText(messageKey: 'legal.riderConsent', slugs: ['rider-terms', 'privacy']),
            ],
          ),
        ),
      ),
    );
  }
}

/// "712345678" → "712 345 678" as you type.
class TzPhoneFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final d = newValue.text.replaceAll(' ', '');
    final b = StringBuffer();
    for (var i = 0; i < d.length; i++) {
      if (i == 3 || i == 6) b.write(' ');
      b.write(d[i]);
    }
    return TextEditingValue(
      text: b.toString(),
      selection: TextSelection.collapsed(offset: b.length),
    );
  }
}

/// OTP: the shared OtpInput (paste, one-time-code autofill), resend with the configured cooldown. The server checks
/// the rider record after the code: ACTIVE signs in; anything else answers with a code shown by [GateScreen].
class RiderOtpScreen extends ConsumerStatefulWidget {
  const RiderOtpScreen({super.key, required this.phone});
  final String phone;
  @override
  ConsumerState<RiderOtpScreen> createState() => _RiderOtpScreenState();
}

class _RiderOtpScreenState extends ConsumerState<RiderOtpScreen> {
  final _ctrl = TextEditingController();
  Timer? _timer;
  int _left = 30;
  bool _busy = false, _success = false, _resending = false;
  String? _error;

  int get _cooldown => ref.read(configProvider).value?.obj('auth')?.integer('otpResendCooldownSeconds', 30) ?? 30;

  @override
  void initState() {
    super.initState();
    _left = _cooldown;
    _tick();
  }

  void _tick() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_left <= 1) t.cancel();
      setState(() => _left = (_left - 1).clamp(0, 999));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _verify(String code) async {
    if (_busy || _success) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final session = ref.read(sessionProvider.notifier);
    try {
      await session.verifyOtp(widget.phone, code);
      HapticFeedback.mediumImpact();
      if (!mounted) return session.finishSignIn();
      setState(() {
        _busy = false;
        _success = true;
      });
      await Future<void>.delayed(Duration(milliseconds: context.reduceMotion ? 120 : 420));
      if (mounted) context.go('/');
      session.finishSignIn();
    } on ApiException catch (e) {
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      _ctrl.clear();
      if (const {'not_a_rider', 'rider_pending', 'rider_suspended', 'account_blocked', 'rider_inactive', 'rider_deletion_requested'}.contains(e.code)) {
        setState(() => _busy = false);
        final reason = e.details['reason']?.toString();
        context.go(Uri(path: '/sign-in/status', queryParameters: {'code': e.code, 'phone': widget.phone, 'reason': ?reason}).toString());
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (e.code) {
          'otp_expired' => ref.s('auth.otp.expired'),
          'otp_too_many' || 'rate_limited' => ref.s('auth.otp.tooMany'),
          _ when e.isNetwork => ref.s('common.offlineAction'),
          _ => ref.s('auth.otp.invalid'),
        };
      });
    }
  }

  Future<void> _resend() async {
    if (_resending || _left > 0) return;
    setState(() => _resending = true);
    try {
      await ref.read(sessionProvider.notifier).requestOtp(widget.phone);
      if (!mounted) return;
      _ctrl.clear();
      setState(() {
        _error = null;
        _left = _cooldown;
      });
      _tick();
      showSwToast(context, ref.s('auth.otp.resent'));
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.isNetwork ? ref.s('common.offlineAction') : e.message, error: true);
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  void _changeNumber() => context.canPop() ? context.pop() : context.go('/sign-in?phone=${Uri.encodeComponent(widget.phone)}');

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final len = ref.watch(configProvider).value?.obj('auth')?.integer('otpLength', 6) ?? 6;
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: _changeNumber),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s4, SwSpace.s6, SwSpace.s6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s('auth.otp.title'), style: context.type.displayL),
              const SizedBox(height: SwSpace.s2),
              Text(s('auth.otp.subtitle', {'phone': widget.phone}), style: context.type.bodyM.copyWith(color: c.muted)),
              const SizedBox(height: SwSpace.s8),
              OtpInput(
                controller: _ctrl,
                length: len,
                error: _error != null,
                enabled: !_busy && !_success,
                success: _success,
                pasteLabel: s('auth.otp.paste'),
                onCompleted: _verify,
              ),
              const SizedBox(height: SwSpace.s4),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 24),
                child: _success
                    ? Row(
                        children: [
                          Icon(Ic.check, size: 18, color: c.success),
                          const SizedBox(width: SwSpace.s2),
                          Text(s('auth.otp.verified'), style: context.type.caption.copyWith(color: c.success)),
                        ],
                      )
                    : _busy
                    ? Row(
                        children: [
                          const PendingSwap(pending: true, child: SizedBox(width: 20, height: 20)),
                          const SizedBox(width: SwSpace.s2),
                          Text(s('common.loading'), style: context.type.caption),
                        ],
                      )
                    : _error != null
                    ? Text(_error!, style: context.type.caption.copyWith(color: c.danger))
                    : Text(s('auth.otp.pasteHint'), style: context.type.caption.copyWith(color: c.subtle)),
              ),
              const SizedBox(height: SwSpace.s4),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: SwSpace.s2,
                runSpacing: SwSpace.s2,
                children: [
                  SwButton(
                    label: _left > 0 ? s('auth.otp.resendIn', {'seconds': _left}) : s('auth.otp.resend'),
                    variant: SwButtonVariant.ghost,
                    onPressed: _left > 0 || _resending || _success ? null : _resend,
                  ),
                  SwButton(label: s('auth.otp.change'), variant: SwButtonVariant.ghost, onPressed: _success ? null : _changeNumber),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Signed in to the OTP but not allowed in: waiting for approval, suspended (with the reason) or not a rider.
class GateScreen extends ConsumerWidget {
  const GateScreen({super.key, required this.code, this.reason, this.phone});
  final String code;
  final String? reason, phone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final (icon, tone, title, body) = switch (code) {
      'rider_pending' => (Ic.clock, c.warning, s('rapp.gate.pending.title'), s('rapp.gate.pending.body')),
      'rider_suspended' || 'rider_inactive' => (Ic.shield, c.danger, s('rapp.gate.suspended.title'), s('rapp.gate.suspended.body')),
      'account_blocked' => (Ic.lock, c.danger, s('rapp.gate.suspended.title'), s('auth.signedOut.blocked')),
      'rider_deletion_requested' => (Ic.trash2, c.muted, s('rapp.gate.deletion.title'), s('rapp.gate.deletion.body')),
      _ => (Ic.bike, c.ink, s('rapp.gate.notRider.title'), s('rapp.gate.notRider.body')),
    };
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SwSpace.s6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _RiderMark(),
              const Spacer(),
              Reveal(
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: tone.withValues(alpha: 0.1)),
                  child: Icon(icon, size: 30, color: tone),
                ),
              ),
              const SizedBox(height: SwSpace.s6),
              Reveal(index: 1, child: Text(title, style: context.type.displayL)),
              const SizedBox(height: SwSpace.s3),
              Reveal(
                index: 2,
                child: Text(body, style: context.type.bodyM.copyWith(color: c.muted)),
              ),
              if (reason != null && reason!.isNotEmpty) ...[
                const SizedBox(height: SwSpace.s4),
                Reveal(
                  index: 3,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(SwSpace.s4),
                    decoration: BoxDecoration(color: c.dangerSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
                    child: Text(s('rapp.gate.reason', {'reason': reason}), style: context.type.bodyS),
                  ),
                ),
              ],
              const Spacer(flex: 2),
              SwButton(label: s('rapp.gate.contact'), icon: Ic.phone, large: true, expand: true, onPressed: () => callSupport(context, ref)),
              const SizedBox(height: SwSpace.s3),
              SwButton(
                label: s('rapp.gate.otherNumber'),
                variant: SwButtonVariant.ghost,
                expand: true,
                onPressed: () => context.go(phone == null ? '/sign-in' : '/sign-in?phone=${Uri.encodeComponent(phone!)}'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Force update: `riderApp.minVersion` is newer than this build.
class UpdateScreen extends ConsumerWidget {
  const UpdateScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final cfg = ref.watch(riderAppConfigProvider);
    final ios = !kIsWeb && Platform.isIOS;
    final url = ios ? cfg.strN('appStoreUrl') : cfg.strN('playStoreUrl');
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SwSpace.s6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _RiderMark(),
              const Spacer(),
              Icon(Ic.download, size: 36, color: context.sw.accent),
              const SizedBox(height: SwSpace.s6),
              Text(s('rapp.update.title'), style: context.type.displayL),
              const SizedBox(height: SwSpace.s3),
              Text(s('rapp.update.body'), style: context.type.bodyM.copyWith(color: context.sw.muted)),
              const Spacer(flex: 2),
              SwButton(
                label: s('rapp.update.cta'),
                variant: SwButtonVariant.premium,
                large: true,
                expand: true,
                onPressed: url == null || url.isEmpty ? null : () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Google Play "prominent disclosure": what is collected, when, and why — shown before the background location
/// prompt. Accepting asks for "while in use" then "all the time"; declining keeps the rider offline.
class DisclosureScreen extends ConsumerWidget {
  const DisclosureScreen({super.key});

  Future<void> _accept(BuildContext context, WidgetRef ref) async {
    ref.read(disclosureProvider.notifier).accept();
    final loc = ref.read(locationServiceProvider);
    await loc.request();
    if (context.mounted) context.pop(true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The text scrolls at large type; the two buttons stay put.
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s10, SwSpace.s6, SwSpace.s4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentSoft),
                      child: Icon(Ic.mapPin, size: 30, color: c.accent),
                    ),
                    const SizedBox(height: SwSpace.s6),
                    Text(s('rapp.disclosure.title'), style: context.type.displayL),
                    const SizedBox(height: SwSpace.s3),
                    Text(s('rapp.disclosure.body'), style: context.type.bodyM.copyWith(color: c.muted)),
                    const SizedBox(height: SwSpace.s6),
                    for (final (i, k) in const ['rapp.disclosure.point1', 'rapp.disclosure.point2', 'rapp.disclosure.point3'].indexed)
                      Reveal(
                        index: i,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: SwSpace.s3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Ic.check, size: 18, color: c.success),
                              const SizedBox(width: SwSpace.s3),
                              Expanded(child: Text(s(k), style: context.type.bodyM)),
                            ],
                          ),
                        ),
                      ),
                    // Play's prominent disclosure must link to the privacy policy.
                    Padding(
                      padding: const EdgeInsets.only(top: SwSpace.s2),
                      child: PressableLink(
                        loaderOverlay: false,
                        onTap: () => openLegal(ref, 'privacy'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: SwSpace.s2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(s('legal.locationLink'), style: context.type.titleS.copyWith(decoration: TextDecoration.underline, decorationColor: c.accent)),
                              const SizedBox(width: SwSpace.s1),
                              Icon(Ic.externalLink, size: 16, color: c.subtle),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s2, SwSpace.s6, SwSpace.s4),
              child: Column(
                children: [
                  SwButton(label: s('rapp.disclosure.accept'), icon: Ic.mapPin, large: true, expand: true, onPressed: () => _accept(context, ref)),
                  const SizedBox(height: SwSpace.s2),
                  SwButton(label: s('rapp.disclosure.decline'), variant: SwButtonVariant.ghost, expand: true, onPressed: () => context.pop(false)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
