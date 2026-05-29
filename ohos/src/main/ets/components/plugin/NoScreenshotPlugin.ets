/*
 * NoScreenshotPlugin for HarmonyOS / OpenHarmony.
 *
 * Implements the same MethodChannel surface as the Android / iOS plugins:
 *   - screenshotOn / screenshotOff / toggleScreenshot
 *   - toggleScreenshotWithImage / toggleScreenshotWithBlur / toggleScreenshotWithColor
 *   - screenshotWithImage / screenshotWithBlur / screenshotWithColor
 *   - startScreenshotListening / stopScreenshotListening
 *   - startScreenRecordingListening / stopScreenRecordingListening
 *
 * Screenshot / recording prevention is achieved through HarmonyOS' window
 * privacy mode (`window.setWindowPrivacyMode(true)`), which blanks the window
 * contents in screenshots, screen recordings and screen sharing — analogous to
 * Android's `FLAG_SECURE`.
 *
 * Active screenshot and recording detection is not supported by the public
 * HarmonyOS APIs, so those methods are accepted as no-ops but the EventChannel
 * still emits a snapshot whenever protection state changes, matching the
 * behaviour the Dart side expects.
 */

import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  EventChannel,
  StreamHandler,
  EventSink,
} from '@ohos/flutter_ohos';
import window from '@ohos.window';
import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { AppStorageV2, UIContext } from '@kit.ArkUI';

const METHOD_CHANNEL_NAME = 'com.flutterplaza.no_screenshot_methods';
const EVENT_CHANNEL_NAME = 'com.flutterplaza.no_screenshot_streams';

const SCREENSHOT_ON = 'screenshotOn';
const SCREENSHOT_OFF = 'screenshotOff';
const TOGGLE_SCREENSHOT = 'toggleScreenshot';
const TOGGLE_IMAGE = 'toggleScreenshotWithImage';
const TOGGLE_BLUR = 'toggleScreenshotWithBlur';
const TOGGLE_COLOR = 'toggleScreenshotWithColor';
const ENABLE_IMAGE = 'screenshotWithImage';
const ENABLE_BLUR = 'screenshotWithBlur';
const ENABLE_COLOR = 'screenshotWithColor';
const START_SCREENSHOT_LISTENING = 'startScreenshotListening';
const STOP_SCREENSHOT_LISTENING = 'stopScreenshotListening';
const START_RECORDING_LISTENING = 'startScreenRecordingListening';
const STOP_RECORDING_LISTENING = 'stopScreenRecordingListening';

const PREF_NAME = 'no_screenshot_pref';
const PREF_PROTECTION = 'is_screenshot_on';
const PREF_IMAGE = 'is_image_overlay_mode_enabled';
const PREF_BLUR = 'is_blur_overlay_mode_enabled';
const PREF_COLOR = 'is_color_overlay_mode_enabled';
const PREF_BLUR_RADIUS = 'blur_radius';
const PREF_COLOR_VALUE = 'color_value';

interface SnapshotPayload {
  screenshot_path: string;
  is_screenshot_on: boolean;
  was_screenshot_taken: boolean;
  is_screen_recording: boolean;
  timestamp: number;
  source_app: string;
}

export default class NoScreenshotPlugin
  implements FlutterPlugin, MethodCallHandler, StreamHandler {

  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private eventSink: EventSink | null = null;
  private context: common.Context | null = null;
  private prefs: preferences.Preferences | null = null;

  private isProtectionOn = false;
  private isImageMode = false;
  private isBlurMode = false;
  private isColorMode = false;
  private blurRadius = 30.0;
  private colorValue = 0xFF000000;

  private isScreenshotListening = false;
  private isRecordingListening = false;

  // ── FlutterPlugin lifecycle ────────────────────────────────────────

  getUniqueClassName(): string {
    return 'NoScreenshotPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.context = binding.getApplicationContext();

    this.methodChannel = new MethodChannel(
      binding.getBinaryMessenger(),
      METHOD_CHANNEL_NAME,
    );
    this.methodChannel.setMethodCallHandler(this);

    this.eventChannel = new EventChannel(
      binding.getBinaryMessenger(),
      EVENT_CHANNEL_NAME,
    );
    this.eventChannel.setStreamHandler(this);

    this.restoreState();
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.methodChannel?.setMethodCallHandler(null);
    this.eventChannel?.setStreamHandler(null);
    this.methodChannel = null;
    this.eventChannel = null;
    this.eventSink = null;
  }

  // ── MethodCallHandler ──────────────────────────────────────────────

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const args = call.args as Record<string, ESObject> | null;
    switch (call.method) {
      case SCREENSHOT_ON:
        this.setPrivacyMode(false)
          .then((ok) => { result.success(ok); this.emitSnapshot(); })
          .catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;

      case SCREENSHOT_OFF:
        this.setPrivacyMode(true)
          .then((ok) => { result.success(ok); this.emitSnapshot(); })
          .catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;

      case TOGGLE_SCREENSHOT:
        this.setPrivacyMode(!this.isProtectionOn)
          .then((ok) => { result.success(ok); this.emitSnapshot(); })
          .catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;

      case TOGGLE_IMAGE:
        this.toggleOverlayMode('image').then((ok) => {
          result.success(ok); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;

      case TOGGLE_BLUR: {
        const radius = this.readDouble(args, 'radius', 30.0);
        this.blurRadius = radius;
        this.toggleOverlayMode('blur').then((ok) => {
          result.success(ok); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;
      }

      case TOGGLE_COLOR: {
        const color = this.readInt(args, 'color', 0xFF000000);
        this.colorValue = color;
        this.toggleOverlayMode('color').then((ok) => {
          result.success(ok); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;
      }

      case ENABLE_IMAGE:
        this.enableOverlayMode('image').then(() => {
          result.success(true); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;

      case ENABLE_BLUR: {
        const radius = this.readDouble(args, 'radius', 30.0);
        this.blurRadius = radius;
        this.enableOverlayMode('blur').then(() => {
          result.success(true); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;
      }

      case ENABLE_COLOR: {
        const color = this.readInt(args, 'color', 0xFF000000);
        this.colorValue = color;
        this.enableOverlayMode('color').then(() => {
          result.success(true); this.emitSnapshot();
        }).catch((e: Error) => result.error('PRIVACY_MODE', e.message, null));
        break;
      }

      case START_SCREENSHOT_LISTENING:
        // HarmonyOS does not expose a system-wide screenshot taken event
        // to third-party apps. We accept the call so the API stays
        // cross-platform and emit a snapshot to confirm the state.
        this.isScreenshotListening = true;
        result.success('Listening started');
        this.emitSnapshot();
        break;

      case STOP_SCREENSHOT_LISTENING:
        this.isScreenshotListening = false;
        result.success('Listening stopped');
        this.emitSnapshot();
        break;

      case START_RECORDING_LISTENING:
        // HarmonyOS does not currently expose screen-recording state
        // callbacks. Accept the call so the API stays cross-platform.
        this.isRecordingListening = true;
        result.success('Recording listening started');
        this.emitSnapshot();
        break;

      case STOP_RECORDING_LISTENING:
        this.isRecordingListening = false;
        result.success('Recording listening stopped');
        this.emitSnapshot();
        break;

      default:
        result.notImplemented();
    }
  }

  // ── StreamHandler ──────────────────────────────────────────────────

  onListen(args: ESObject, events: EventSink): void {
    this.eventSink = events;
    this.emitSnapshot();
  }

  onCancel(args: ESObject): void {
    this.eventSink = null;
  }

  // ── Privacy mode (FLAG_SECURE equivalent) ──────────────────────────

  private async setPrivacyMode(enabled: boolean): Promise<boolean> {
    const abiContext = AppStorageV2.connect(UIContext, 'uiContext', () => new UIContext())
    ?.getHostContext() as common.UIAbilityContext;
    try {
      const win = await window.getLastWindow(abiContext);
      await win.setWindowPrivacyMode(enabled);
      this.isProtectionOn = enabled;
      await this.savePreference(PREF_PROTECTION, enabled);
      return true;
    } catch (err) {
      console.error('NoScreenshot: setWindowPrivacyMode failed: ' + JSON.stringify(err));
      return false;
    }
  }

  private async toggleOverlayMode(mode: 'image' | 'blur' | 'color'): Promise<boolean> {
    const wasOn = mode === 'image' ? this.isImageMode
      : mode === 'blur' ? this.isBlurMode
      : this.isColorMode;
    if (wasOn) {
      this.clearOverlayModes();
      const ok = await this.setPrivacyMode(false);
      return !ok;
    }
    await this.enableOverlayMode(mode);
    return true;
  }

  private async enableOverlayMode(mode: 'image' | 'blur' | 'color'): Promise<void> {
    this.clearOverlayModes();
    if (mode === 'image') {
      this.isImageMode = true;
      await this.savePreference(PREF_IMAGE, true);
    } else if (mode === 'blur') {
      this.isBlurMode = true;
      await this.savePreference(PREF_BLUR, true);
      await this.savePreference(PREF_BLUR_RADIUS, this.blurRadius);
    } else {
      this.isColorMode = true;
      await this.savePreference(PREF_COLOR, true);
      await this.savePreference(PREF_COLOR_VALUE, this.colorValue);
    }
    // HarmonyOS' privacy mode renders a system-controlled mask in
    // screenshots / app-switcher previews, so the chosen overlay style
    // is recorded for parity with other platforms but the visible mask
    // is the one supplied by the OS.
    await this.setPrivacyMode(true);
  }

  private clearOverlayModes(): void {
    this.isImageMode = false;
    this.isBlurMode = false;
    this.isColorMode = false;
    this.savePreference(PREF_IMAGE, false);
    this.savePreference(PREF_BLUR, false);
    this.savePreference(PREF_COLOR, false);
  }

  // ── Event channel ──────────────────────────────────────────────────

  private emitSnapshot(): void {
    if (!this.eventSink) {
      return;
    }
    const payload: SnapshotPayload = {
      screenshot_path: '',
      is_screenshot_on: this.isProtectionOn,
      was_screenshot_taken: false,
      is_screen_recording: false,
      timestamp: Date.now(),
      source_app: '',
    };
    this.eventSink.success(JSON.stringify(payload));
  }

  // ── Preferences (persistent state) ─────────────────────────────────

  private async getPrefs(): Promise<preferences.Preferences | null> {
    if (this.prefs) return this.prefs;
    if (!this.context) return null;
    try {
      this.prefs = await preferences.getPreferences(this.context, PREF_NAME);
      return this.prefs;
    } catch (err) {
      console.error('NoScreenshot: getPreferences failed: ' + JSON.stringify(err));
      return null;
    }
  }

  private async savePreference(key: string, value: boolean | number): Promise<void> {
    const prefs = await this.getPrefs();
    if (!prefs) return;
    try {
      await prefs.put(key, value);
      await prefs.flush();
    } catch (err) {
      console.error('NoScreenshot: savePreference failed: ' + JSON.stringify(err));
    }
  }

  private async restoreState(): Promise<void> {
    const prefs = await this.getPrefs();
    if (!prefs) return;
    try {
      this.isProtectionOn = (await prefs.get(PREF_PROTECTION, false)) as boolean;
      this.isImageMode = (await prefs.get(PREF_IMAGE, false)) as boolean;
      this.isBlurMode = (await prefs.get(PREF_BLUR, false)) as boolean;
      this.isColorMode = (await prefs.get(PREF_COLOR, false)) as boolean;
      this.blurRadius = (await prefs.get(PREF_BLUR_RADIUS, 30.0)) as number;
      this.colorValue = (await prefs.get(PREF_COLOR_VALUE, 0xFF000000)) as number;
      if (this.isProtectionOn || this.isImageMode || this.isBlurMode || this.isColorMode) {
        await this.setPrivacyMode(true);
      }
    } catch (err) {
      console.error('NoScreenshot: restoreState failed: ' + JSON.stringify(err));
    }
  }

  // ── Argument helpers ───────────────────────────────────────────────

  private readDouble(
    args: Record<string, Object> | null,
    key: string,
    fallback: number,
  ): number {
    if (!args) return fallback;
    const value = args[key];
    return typeof value === 'number' ? value as number : fallback;
  }

  private readInt(
    args: Record<string, Object> | null,
    key: string,
    fallback: number,
  ): number {
    if (!args) return fallback;
    const value = args[key];
    return typeof value === 'number' ? Math.trunc(value as number) : fallback;
  }
}
