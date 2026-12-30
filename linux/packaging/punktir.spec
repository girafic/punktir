# Used by build.sh, the finished files are in %%{app_root}.
%global debug_package %{nil}
%global _build_id_links none
# Everything is built already. Nothing should be stripped or changed.
%global __os_install_post %{nil}
%global _binary_payload w19.zstdio
# The libraries of the app are only for the app.
%global __provides_exclude_from ^%{_prefix}/lib/punktir/.*$
%global __requires_exclude ^lib(app|flutter_linux_gtk|pp_native|.*_plugin)\\.so.*$

Name:           punktir
Version:        %{app_version}
Release:        1
Summary:        Native editor for Penpot files
License:        MPL-2.0
URL:            https://github.com/girafic/punktir
Vendor:         girafic
# Plugins need WebKitGTK. Its package has another name on every system.
Recommends:     libwebkit2gtk-4.1.so.0()(64bit)
Recommends:     xdg-utils
Requires:       hicolor-icon-theme
# They tell the desktop about the app and its files.
Requires:       desktop-file-utils
Requires:       shared-mime-info

%description
Punktir opens, edits and saves the files of Penpot, the open design tool. It
works offline on your device, or connected to a Penpot server together with
others. Plugins need WebKitGTK.

%install
mkdir -p %{buildroot}
cp -a %{app_root}/usr %{buildroot}/
cp %{app_root}/LICENSES.txt %{_builddir}/LICENSES.txt

%files
%license LICENSES.txt
%{_bindir}/punktir
%{_prefix}/lib/punktir
%{_datadir}/applications/de.girafic.punktir.desktop
%{_datadir}/mime/packages/de.girafic.punktir.xml
%{_datadir}/metainfo/de.girafic.punktir.metainfo.xml
%{_datadir}/icons/hicolor/*/apps/de.girafic.punktir.*
