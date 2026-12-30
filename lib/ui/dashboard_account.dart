import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../online/account.dart';
import '../online/dashboard_desk.dart';
import '../platform/font_store.dart';
import '../platform/offline_files.dart';
import '../platform/settings.dart';
import 'canvas_menu.dart';
import 'controls.dart';
import 'dashboard_files.dart';
import 'dashboard_menus.dart';
import 'dashboard_team.dart';
import 'dialogs.dart';
import 'font_dialog.dart';
import 'offline_list.dart';
import 'theme.dart';
import 'updates.dart';

/// Pages about the own account: profile, password, notifications and access
/// tokens, after `ui/settings` in Penpot.
class DashAccountPage extends StatelessWidget {
  const DashAccountPage({
    super.key,
    required this.desk,
    required this.menus,
    required this.settings,
    this.fonts,
    this.offline,
  });

  final DashboardDesk desk;
  final DashboardMenus menus;
  final AppSettings settings;
  final FontStore? fonts;
  final OfflineFiles? offline;

  @override
  Widget build(BuildContext context) {
    final profile = desk.profile;
    if (desk.section == DashSection.accessKeys) {
      return _AccessKeys(desk: desk, menus: menus);
    }
    if (desk.section == DashSection.options) {
      return _Options(settings: settings, fonts: fonts, offline: offline);
    }
    if (profile == null) return _wait(context, tr('Loading your account…'));
    return switch (desk.section) {
      DashSection.password => _PasswordForm(desk: desk),
      DashSection.notifications => _Notifications(
        // After saving, what is on the server counts again.
        key: ValueKey(profile.notifications),
        desk: desk,
        saved: profile.notifications,
      ),
      _ => _ProfileForm(
        key: ValueKey((profile.name, profile.email)),
        desk: desk,
        menus: menus,
        profile: profile,
      ),
    };
  }
}

Widget _wait(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.all(32),
  child: Text(
    text,
    textAlign: TextAlign.center,
    style: PpTheme.of(context).type.titleSmall.copyWith(
      color: PpTheme.of(context).colors.foregroundSecondary,
    ),
  ),
);

/// Column in the middle with a [title], like `form-container` in Penpot. The
/// form in it is narrower than the page.
class _Column extends StatelessWidget {
  const _Column({
    required this.title,
    required this.children,
    this.width = 368,
  });

  final String title;
  final List<Widget> children;
  final double width;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        Sp.xl,
        constraints.maxWidth < 600 ? Sp.xl : 80,
        Sp.xl,
        120,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: 500,
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Sp.xl,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: Sp.l),
                    child: Text(
                      title,
                      style: PpTheme.of(context).type.titleLarge,
                    ),
                  ),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Labeled extends StatelessWidget {
  const _Labeled({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sp.xs,
    children: [
      Text(label, style: PpTheme.of(context).type.bodySmall),
      child,
    ],
  );
}

/// Text that looks like a link.
class _Link extends StatelessWidget {
  const _Link({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: Hover(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Text(
          label,
          style: PpTheme.of(context).type.bodyMedium.copyWith(
            color: PpTheme.of(context).colors.accentPrimary,
            decoration: hovered ? TextDecoration.underline : null,
          ),
        ),
      ),
    ),
  );
}

const double _fieldHeight = 40;

class _ProfileForm extends StatefulWidget {
  const _ProfileForm({
    super.key,
    required this.desk,
    required this.menus,
    required this.profile,
  });

  final DashboardDesk desk;
  final DashboardMenus menus;
  final AccountProfile profile;

  @override
  State<_ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<_ProfileForm> {
  late String _name = widget.profile.name;

  bool get _isChanged =>
      _name.trim().isNotEmpty &&
      _name.trim().length <= 250 &&
      _name.trim() != widget.profile.name;

  void _save() {
    if (_isChanged) unawaited(widget.desk.renameAccount(_name));
  }

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return _Column(
      title: tr('Profile'),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _AccountPhoto(
            photo: DashPhoto(
              desk: widget.desk,
              name: widget.profile.name,
              // The picture can have changed without anything starting anew
              // here.
              photoId: widget.desk.profile?.photoId,
              size: 148,
            ),
            onChange: widget.menus.actions.chooseAccountPhoto,
            onDelete: () => widget.menus.deletePhoto(context),
          ),
        ),
        _Labeled(
          label: tr('Your name'),
          child: PpTextField(
            value: _name,
            height: _fieldHeight,
            onChanged: (text) => setState(() => _name = text),
            onSubmitted: (_) {},
            onEnter: _save,
          ),
        ),
        _Labeled(
          label: tr('Email'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: Sp.m,
            children: [
              Container(
                height: _fieldHeight,
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: Sp.s),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.backgroundQuaternary),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  widget.profile.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmallMuted,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: _Link(
                  label: tr('Change email'),
                  onTap: () =>
                      widget.menus.changeEmail(context, widget.profile.email),
                ),
              ),
            ],
          ),
        ),
        PpButton(
          label: tr('Save settings'),
          primary: true,
          onTap: _isChanged ? _save : null,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: _Link(
            label: tr('Want to remove your account?'),
            onTap: () => widget.menus.deleteAccount(context),
          ),
        ),
      ],
    );
  }
}

/// Photo of the account. Under the mouse, it can be replaced and deleted.
class _AccountPhoto extends StatelessWidget {
  const _AccountPhoto({
    required this.photo,
    required this.onChange,
    required this.onDelete,
  });

  final DashPhoto photo;
  final VoidCallback onChange;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    return Hover(
      builder: (context, hovered) => SizedBox.square(
        dimension: photo.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Semantics(
              button: true,
              label: tr('Change photo'),
              child: GestureDetector(onTap: onChange, child: photo),
            ),
            if (hovered)
              IgnorePointer(
                child: ExcludeSemantics(
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: colors.accentTertiary.withValues(alpha: 0.8),
                    ),
                    child: Text(tr('Update'), style: type.titleLarge),
                  ),
                ),
              ),
            if (photo.photoId != null && (hovered || isTouchDevice))
              Positioned(
                top: Sp.xs,
                right: Sp.xs,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.backgroundPrimary,
                  ),
                  child: PpIconButton(
                    icon: 'delete',
                    label: tr('Delete photo'),
                    onTap: onDelete,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Language and theme, `settings/options.cljs` in Penpot, and where fonts come
/// from. Here all of it only applies on this device and at once.
class _Options extends StatelessWidget {
  const _Options({
    required this.settings,
    required this.fonts,
    required this.offline,
  });

  final AppSettings settings;
  final FontStore? fonts;
  final OfflineFiles? offline;

  static Widget _section(BuildContext context, String title) =>
      PpHeadline(title, color: PpTheme.of(context).colors.foregroundPrimary);

  static String _nameOf(ThemeChoice theme) => switch (theme) {
    ThemeChoice.dark => tr('Dark'),
    ThemeChoice.light => tr('Light'),
    ThemeChoice.system => tr('System theme'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => _Column(
      title: tr('Settings'),
      children: [
        _section(context, tr('Language')),
        _Labeled(
          label: tr('Select UI language'),
          child: LanguageField(settings: settings),
        ),
        _section(context, tr('UI theme')),
        _Labeled(
          label: tr('Select theme'),
          child: PpSelect(
            label: tr('Select theme'),
            value: _nameOf(settings.theme),
            selected: settings.theme.name,
            options: () => [
              for (final theme in ThemeChoice.values)
                PpOption(theme.name, _nameOf(theme)),
            ],
            onSelected: (option) =>
                settings.theme = ThemeChoice.values.byName(option.id),
          ),
        ),
        if (fonts case final fonts?) ...[
          _section(context, tr('Fonts')),
          FontSourceField(store: fonts),
        ],
        if (offline case final offline?) ...[
          _section(context, tr('Offline')),
          OfflineField(files: offline, settings: settings),
        ],
        if (UpdateScope.of(context) case final updates?) ...[
          _section(context, tr('Updates')),
          UpdateField(updates: updates),
        ],
      ],
    ),
  );
}

class _PasswordForm extends StatefulWidget {
  const _PasswordForm({required this.desk});

  final DashboardDesk desk;

  @override
  State<_PasswordForm> createState() => _PasswordFormState();
}

class _PasswordFormState extends State<_PasswordForm> {
  String _old = '';
  String _first = '';
  String _second = '';
  bool _isBusy = false;

  String? get _problem => _first.isEmpty
      ? null
      : _first.length < 8
      ? tr('The new password needs at least 8 characters.')
      : _second.isNotEmpty && _second != _first
      ? tr('The two new passwords do not match.')
      : null;

  bool get _isReady =>
      !_isBusy && _old.isNotEmpty && _first.length >= 8 && _second == _first;

  Future<void> _save() async {
    if (!_isReady) return;
    setState(() => _isBusy = true);
    final isDone = await widget.desk.changePassword(
      old: _old,
      password: _first,
    );
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      if (!isDone) return;
      _old = _first = _second = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final muted = PpTheme.of(context).type.bodySmallMuted;
    if (!widget.desk.hasSession) {
      return _wait(
        context,
        tr(
          'The editor is signed in with an access token. To change the '
          'password, sign in with email and password.',
        ),
      );
    }
    Widget field(String label, String value, ValueChanged<String> onChanged) =>
        _Labeled(
          label: label,
          child: PpTextField(
            value: value,
            height: _fieldHeight,
            secret: true,
            onChanged: (text) => setState(() => onChanged(text)),
            onSubmitted: (_) {},
            onEnter: () => unawaited(_save()),
          ),
        );
    return _Column(
      title: tr('Change password'),
      children: [
        field(tr('Old password'), _old, (text) => _old = text),
        field(tr('New password'), _first, (text) => _first = text),
        field(tr('Confirm password'), _second, (text) => _second = text),
        if (_problem case final problem?) Text(problem, style: muted),
        PpButton(
          label: tr('Change password'),
          primary: true,
          onTap: _isReady ? () => unawaited(_save()) : null,
        ),
        Text(
          tr(
            'After this you have to sign in again on all other devices and in '
            'the browser.',
          ),
          style: muted,
        ),
      ],
    );
  }
}

class _Notifications extends StatefulWidget {
  const _Notifications({super.key, required this.desk, required this.saved});

  final DashboardDesk desk;
  final AccountNotifications saved;

  @override
  State<_Notifications> createState() => _NotificationsState();
}

class _NotificationsState extends State<_Notifications> {
  late NotifyAbout _comments = widget.saved.comments;
  late NotifyAbout _mailed = widget.saved.mailedComments;
  late bool _invitations = widget.saved.mailsInvitations;

  AccountNotifications get _wish => (
    comments: _comments,
    mailedComments: _mailed,
    mailsInvitations: _invitations,
  );

  @override
  Widget build(BuildContext context) {
    final colors = PpTheme.of(context).colors;
    Widget group(String title, List<Widget> options) => Padding(
      padding: const EdgeInsets.only(left: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sp.m,
        children: [
          PpHeadline(title, color: colors.foregroundPrimary),
          ...options,
        ],
      ),
    );
    List<Widget> choice(
      NotifyAbout value,
      ValueChanged<NotifyAbout> onChanged,
    ) => [
      for (final option in NotifyAbout.values)
        PpRadio(
          label: option.label,
          selected: option == value,
          onTap: () => setState(() => onChanged(option)),
        ),
    ];
    return _Column(
      title: tr('Notifications'),
      width: 400,
      children: [
        PpHeadline(tr('Dashboard notifications')),
        group(
          tr('File comments'),
          choice(_comments, (value) => _comments = value),
        ),
        PpHeadline(tr('Email notifications')),
        group(tr('File comments'), choice(_mailed, (value) => _mailed = value)),
        group(tr('Invites and requests'), [
          for (final (value, label) in [
            (true, tr('All types of invites and requests')),
            (false, tr('None')),
          ])
            PpRadio(
              label: label,
              selected: value == _invitations,
              onTap: () => setState(() => _invitations = value),
            ),
        ]),
        PpButton(
          label: tr('Update settings'),
          primary: true,
          onTap: _wish == widget.saved
              ? null
              : () => unawaited(widget.desk.setNotifications(_wish)),
        ),
      ],
    );
  }
}

class _AccessKeys extends StatelessWidget {
  const _AccessKeys({required this.desk, required this.menus});

  final DashboardDesk desk;
  final DashboardMenus menus;

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final keys = desk.accessKeys;
    if (keys == null) return _wait(context, tr('Loading access tokens…'));
    final muted = type.bodyMedium.copyWith(color: colors.foregroundSecondary);
    return _Column(
      title: tr('Integrations'),
      width: 500,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Sp.m,
          children: [
            Text(tr('Personal access tokens'), style: type.titleMedium),
            Text(
              tr(
                'Personal access tokens function like an alternative to our '
                'login/password authentication system and can be used to allow '
                'an application to access the internal Penpot API',
              ),
              style: muted,
            ),
            PpButton(
              label: tr('Create new access token'),
              primary: true,
              onTap: () => menus.createKey(context),
            ),
            if (keys.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(Sp.m),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.backgroundQuaternary),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${tr('You have no tokens so far.')}\n'
                  '${tr('Press the button "Create new access token" to generate '
                  'one.')}',
                  textAlign: TextAlign.center,
                  style: muted,
                ),
              ),
            for (final key in keys) _row(context, key),
          ],
        ),
      ],
    );
  }

  Widget _row(BuildContext context, AccessKey key) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final note = Text(
      switch (key.expires) {
        null => tr('No expiration date'),
        final day when key.isExpired => tr('Expired on {0}', [
          L10n.shortDay(day),
        ]),
        final day => tr('Expires on {0}', [L10n.shortDay(day)]),
      },
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: key.isExpired ? type.bodySmall : type.bodySmallMuted,
    );
    return Container(
      height: 64,
      padding: const EdgeInsets.only(left: Sp.l, right: Sp.s),
      decoration: BoxDecoration(
        color: colors.backgroundTertiary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: Sp.l,
        children: [
          Expanded(
            flex: 45,
            child: Text(
              key.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodyMedium,
            ),
          ),
          Expanded(
            flex: 45,
            child: Align(
              alignment: Alignment.centerLeft,
              child: !key.isExpired
                  ? note
                  : Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: Sp.m,
                        vertical: Sp.s,
                      ),
                      decoration: BoxDecoration(
                        color: colors.backgroundWarning,
                        border: Border.all(color: colors.accentWarning),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: note,
                    ),
            ),
          ),
          DashMenuButton(
            label: tr('Options for “{0}”', [key.name]),
            menu: () => [
              MenuEntry(tr('Delete'), () => menus.deleteKey(context, key)),
            ],
          ),
        ],
      ),
    );
  }
}
