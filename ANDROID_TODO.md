# ToDoz Android: publishing checklist

Publishing is not the priority right now. Come back to this list when it is.
Tick a box when it is done: change `[ ]` to `[x]`.

## Already done

- [x] App id `dev.polla.todoz`, release signing with the upload key
- [x] Signed AAB uploaded to Internal testing (release 1.0.0 (2))
- [x] Store pictures made: `assets/branding/play/` (512 icon, banner, 6 screenshots)
- [x] Short and full descriptions written
- [x] Privacy policy live at https://todoz.polla.dev/privacy (sync only to the user's own server)

## 1. Keep the key safe (most important)

- [ ] Back up `C:\keys\todoz-release.jks` in two places (for example a USB stick and a cloud drive)
- [ ] Write the key password in a password manager
- [ ] Change the key password (it was typed in a chat). Then update `android/key.properties`

## 2. Store listing (Grow users > Store presence > Main store listing)

- [ ] App name `ToDoz`
- [ ] Short description and full description pasted
- [ ] App icon: `assets/branding/play/icon-512.png`
- [ ] Feature graphic: `assets/branding/play/feature-graphic-1024x500.png`
- [ ] Phone screenshots 1 to 6: `assets/branding/play/screenshots/`
- [ ] Save

## 3. App content forms (Dashboard > Set up your app)

- [ ] Privacy policy URL: `https://todoz.polla.dev/privacy`
- [ ] Data safety: answer **No** to "collect or share any of the required user data types", save
- [ ] App access: all functions available without a login
- [ ] Ads: No ads
- [ ] Content rating questionnaire
- [ ] Target audience: adults, not for children
- [ ] Location permissions declaration (background location: reminder when you arrive at or leave a saved place)
- [ ] Alarms and reminders (exact alarm) declaration, if Play asks
- [ ] Government, financial and health apps declarations: answer No
- [ ] Declare trader status (banner on the Dashboard, due by February 2027)

## 4. Testing and release

- [ ] Retry the Internal testing link on the phone (the install error may pass after the store listing exists)
- [ ] Check whether Play asks for a closed test first (some accounts need 12 testers for 14 days)
- [ ] Send the app for review, then promote to Production
- [ ] Phones that have the website APK must uninstall it before installing from Play (different signing key)

## Other parts, later

- [ ] Rebuild the Windows installer with the new logo (the one on the website is still October's)
- [ ] Windows code signing
- [ ] Show the app version in Settings > About
- [ ] Fix the dead `#server-cli` link in `landing/help.html`
- [ ] Web registration and admin page (decide: invite only, or open with approval)
