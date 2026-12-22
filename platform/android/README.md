# How to Build Solar2D's Android Software

## Android games and TV

This fork classifies all Android builds as games on the application element. It sets `android:appCategory="game"` on modern Android and keeps `android:isGame="true"` for pre-26 devices and TV launchers. Projects can omit `android.isGame` in build.settings.

Set `android.supportsTV = true` in build.settings to add the TV launcher and make touch input optional. In Lua, `system.getInfo("isAndroidTV")` checks Android's Leanback system feature independently of controller type. It returns a boolean on Android.

## Android debug symbols

The `BuildTools` artifact includes `AndroidDebugSymbols.zip` with the unstripped engine libraries grouped by ABI. Tagged releases attach it as `AndroidDebugSymbols-<year>.<build>.<fork>.zip`. Use the archive from the same engine build as the app. Native plugins may need their own symbols.

## Setup

To check out repository on proper branch use this command:
```bash
git clone --recurse-submodules -j8 https://github.com/coronalabs/corona.git
```

To run and debug Solar2D for Android create directory `platform/test/assets2` and put your project there (`platform/test/assets2/main.lua` must exist).

## Android Studio

Currently Solar2D for Android is built with Gradle build system. It is well integrated with Android Studio or IntelliJ IDEA (pro or community) which can be used as IDE. To do this open, start the IDE, in welcome Window click "Open existing Android Studio project" and select `platform/android` directory.

__WARNING:__ Do not update Android Plugin if requested. It would break the build.

### Setting up plugins

To set up all plugins in `build.settings` run `setUpCoronaAppAndPlugins` Gradle task. This will download all plugins and rewrite the `AndroidManifest.xml` with values required provided by plugins. To run Gradle task from Android Studio press "Execute Gradle Task" button, which has icon of an elephant, in Gradle tool window (View -> Tool Windows -> Gradle).

### Running a Gradle task

To run a gradle task in Android Studio, do the following:
1. Open the Gradle panel (it can be also opened via menu View -> Tool Windows -> Gradle)
2. Press "Execute Gradle Task" button
3. Paste or type gradle job name and press Enter

![Android Studio Screenshot](https://i.imgur.com/ysKdRi9.png)

Alternatively, you can double tab the Ctrl key on keyboard to show the "Run Anything" window, then type `gradle`, followed by space and desired gradle target to achieve same result as in step &#35;3.

## Detect Google automated tests

On Android, `system.getInfo("isGoogleAutomatedTest")` returns `true` when the [Firebase Test Lab setting](https://firebase.google.com/docs/test-lab/troubleshooting) is `"true"`. This includes Google Play pre-launch reports running on Test Lab. A missing or restricted setting returns `false`.

To check the flag on a disposable emulator, print `system.getInfo("isGoogleAutomatedTest")` in `main.lua` and relaunch the app after each command. Expect `true`, `false`, then `false`.

```sh
adb -e shell settings put system firebase.test.lab true
adb -e shell settings put system firebase.test.lab false
adb -e shell settings delete system firebase.test.lab
```
