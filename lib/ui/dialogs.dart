import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/settings.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'theme.dart';

/// Shows [builder] above everything else in the tab, a click beside it closes
/// it. Where [passes] agrees, it goes to what is below instead.
Future<T?> showPpPopover<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  Color barrier = const Color(0x00000000),
  bool Function(Offset global)? passes,
}) => Navigator.of(context).push(
  _PopoverRoute<T>(
    passes: passes,
    barrierColor: barrier,
    pageBuilder: (context, _, _) => builder(context),
  ),
);

class _PopoverRoute<T> extends RawDialogRoute<T> {
  _PopoverRoute({
    required super.pageBuilder,
    required super.barrierColor,
    required this.passes,
  }) : super(
         barrierDismissible: true,
         barrierLabel: tr('Close'),
         transitionDuration: Duration.zero,
       );

  final bool Function(Offset global)? passes;

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    final passes = this.passes;
    return passes == null ? barrier : _Gate(passes: passes, child: barrier);
  }
}

/// Lets pointers through where [passes] agrees.
class _Gate extends SingleChildRenderObjectWidget {
  const _Gate({required this.passes, required super.child});

  final bool Function(Offset global) passes;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGate(passes);

  @override
  void updateRenderObject(BuildContext context, _RenderGate renderObject) =>
      renderObject.passes = passes;
}

class _RenderGate extends RenderProxyBox {
  _RenderGate(this.passes);

  bool Function(Offset global) passes;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !passes(localToGlobal(position)) &&
      super.hitTest(result, position: position);
}

/// Menu at the position [at] in screen coordinates.
Future<void> showPpMenu(
  BuildContext context,
  Offset at,
  List<MenuEntry> entries,
) {
  var open = true;
  return showPpPopover<void>(
    context,
    builder: (context) => CanvasMenu(
      at: at,
      entries: entries,
      // At once and not with `maybePop`: if the entry opens a dialog, the menu
      // would stay below it otherwise.
      onClose: () {
        if (!open) return;
        open = false;
        Navigator.of(context).pop();
      },
    ),
  );
}

/// Confirmation before deleting, like `confirm.cljs` in Penpot. Enter agrees.
Future<bool> askToDelete(
  BuildContext context, {
  required String title,
  required String text,
}) => askToAgree(context, title: title, text: text, isDanger: true);

/// Confirmation that Enter agrees to. [label] is on the button for it.
Future<bool> askToAgree(
  BuildContext context, {
  required String title,
  required String text,
  String label = 'OK',
  String? cancel,
  bool isDanger = false,
}) async =>
    await showPpPopover<bool>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) {
        void close(bool agreed) => Navigator.of(context).pop(agreed);
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter): () => close(true),
          },
          child: Focus(
            autofocus: true,
            child: PpDialog.fitted(
              title: title,
              text: text,
              actions: [
                PpButton(
                  label: cancel ?? tr('Cancel'),
                  onTap: () => close(false),
                ),
                PpButton(
                  label: label,
                  danger: isDanger,
                  primary: !isDanger,
                  onTap: () => close(true),
                ),
              ],
            ),
          ),
        );
      },
    ) ??
    false;

/// Step of the arrow keys, `nudge-modal` in Penpot.
Future<void> askForNudge(BuildContext context, AppSettings settings) =>
    showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => PpDialog(
        title: tr('Nudge amount'),
        actions: [
          PpButton(
            label: tr('Done'),
            primary: true,
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => Row(
            spacing: Sp.xs,
            children: [
              Expanded(
                child: PpNumberField(
                  label: tr('Small nudge'),
                  value: settings.nudgeSmall,
                  min: 0.01,
                  onChanged: (value, {required continuous}) =>
                      settings.nudgeSmall = value,
                ),
              ),
              Expanded(
                child: PpNumberField(
                  label: tr('Big nudge'),
                  value: settings.nudgeBig,
                  min: 0.01,
                  onChanged: (value, {required continuous}) =>
                      settings.nudgeBig = value,
                ),
              ),
            ],
          ),
        ),
      ),
    );

/// Language of the interface. The dashboard has the field too, under
/// “Settings”.
Future<void> askForLanguage(BuildContext context, AppSettings settings) =>
    showPpPopover<void>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) => PpDialog(
        title: tr('Language'),
        text: tr(
          'What has not been translated in Penpot yet is shown in English.',
        ),
        actions: [
          PpButton(
            label: tr('Done'),
            primary: true,
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
        child: LanguageField(settings: settings),
      ),
    );

class LanguageField extends StatelessWidget {
  const LanguageField({super.key, required this.settings});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => PpSelect(
      label: tr('Language'),
      value: settings.language?.name ?? tr('Automatic (system)'),
      selected: settings.language?.code ?? '',
      searchable: true,
      options: () => [
        PpOption('', tr('Automatic (system)')),
        for (final language in AppLanguage.all)
          PpOption(language.code, language.name),
      ],
      onSelected: (option) => settings.language = AppLanguage.of(option.id),
    ),
  );
}

enum UnsavedChoice { save, discard }

/// Asks before changes are lost. `null` when canceled.
Future<UnsavedChoice?> askAboutUnsaved(BuildContext context, String name) =>
    showPpPopover<UnsavedChoice>(
      context,
      barrier: const Color(0x99000000),
      builder: (context) {
        void close([UnsavedChoice? choice]) =>
            Navigator.of(context).pop(choice);
        return PpDialog(
          title: tr('Save changes?'),
          text: tr('“{0}” has unsaved changes.', [name]),
          actions: [
            PpButton(
              label: tr('Discard'),
              onTap: () => close(UnsavedChoice.discard),
            ),
            PpButton(label: tr('Cancel'), onTap: close),
            PpButton(
              label: tr('Save'),
              primary: true,
              onTap: () => close(UnsavedChoice.save),
            ),
          ],
        );
      },
    );

enum RemoteChoice { update, copy }

/// Asks before a file on the server is changed. [update] is on the button for
/// it, with `null` only the way through a new file remains. `null` when
/// canceled.
Future<RemoteChoice?> askAboutRemote(
  BuildContext context, {
  required String title,
  required String text,
  required String? update,
}) => showPpPopover<RemoteChoice>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) {
    void close([RemoteChoice? choice]) => Navigator.of(context).pop(choice);
    return PpDialog(
      title: title,
      text: text,
      actions: [
        PpButton(label: tr('Cancel'), onTap: close),
        PpButton(
          label: tr('As a new file'),
          primary: update == null,
          onTap: () => close(RemoteChoice.copy),
        ),
        if (update != null)
          PpButton(
            label: update,
            primary: true,
            onTap: () => close(RemoteChoice.update),
          ),
      ],
    );
  },
);

class PpDialog extends StatelessWidget {
  const PpDialog({
    super.key,
    required this.title,
    this.text,
    this.child,
    this.actions = const [],
    this.width = 400,
  });

  /// Only as wide as [text] needs, within the limits of Penpot.
  const PpDialog.fitted({
    super.key,
    required this.title,
    required String this.text,
    this.actions = const [],
  }) : width = null,
       child = null;

  final String title;
  final String? text;
  final Widget? child;
  final List<Widget> actions;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final isFitted = width == null;
    final content = Padding(
      padding: const EdgeInsets.all(Sp.xxxl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title.toUpperCase(),
            semanticsLabel: title,
            style: type.bodyLarge,
          ),
          if (text case final text?) ...[
            SizedBox(height: isFitted ? Sp.xxl : Sp.l),
            Text(
              text,
              style: (isFitted ? type.bodyLarge : type.bodyMedium).copyWith(
                color: colors.foregroundSecondary,
              ),
            ),
          ],
          if (child case final child?) ...[
            const SizedBox(height: Sp.xxl),
            Flexible(child: child),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: Sp.xxl),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: Sp.l,
              runSpacing: Sp.s,
              children: actions,
            ),
          ],
        ],
      ),
    );
    return SafeArea(
      child: Center(
        child: Container(
          margin: const EdgeInsets.all(Sp.xl),
          constraints: BoxConstraints(
            minWidth: width ?? 364,
            maxWidth: width ?? 512,
          ),
          decoration: BoxDecoration(
            color: colors.backgroundPrimary,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.backgroundQuaternary, width: 2),
          ),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              if (isFitted) IntrinsicWidth(child: content) else content,
              Positioned(
                top: Sp.s,
                right: Sp.s,
                child: PpIconButton(
                  icon: 'close',
                  label: tr('Close'),
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
