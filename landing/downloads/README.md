# ToDoz Binary Distribution

Place compiled client installer files in this directory:
- `ToDoz-Setup.msi` (Windows MSI Installer)
- `ToDoz.apk` (Android APK)
- `ToDoz-amd64.deb` (Linux package for Ubuntu 24.04+ and Debian 13+)

Files placed in this directory are served directly by Caddy with streaming download headers at `/downloads/<filename>`.
