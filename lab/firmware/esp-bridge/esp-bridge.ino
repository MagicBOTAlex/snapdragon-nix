// aspire-bridge: ESP32 serial console (+ keyboard on S3) bridge for the
// Acer Aspire 14 AI bring-up.
//
//   laptop <--USB--> ESP32 <--Wi-Fi TCP / BLE NUS--> dev host
//
// USB side (laptop sees VID 303a):
//   - CDC-ACM serial (ttyACM*), the laptop runs a getty on it (aspire14.nix).
//     C3: built-in USB-Serial-JTAG.  S3: TinyUSB CDC.
//   - S3 only: HID boot-protocol keyboard, usable in UEFI / boot menus.
//
// Network side:
//   - TCP 23: raw bridge to the serial line (one client; a new one replaces the
//     old; the last 8 KiB from the laptop are replayed on connect).
//   - TCP 24: one-line status, then close.
//   - TCP 25 (S3): keyboard commands, one per line:
//       key <combo> [count]     e.g. key f12 | key ctrl+alt+delete | key down 3
//       type <text>             types the rest of the line (US layout)
//       spam <combo> <seconds>  press repeatedly now (every 150 ms)
//       arm <combo> <seconds>   saved to flash; spam on next USB enumeration
//                               (laptop power-on/reboot), even before Wi-Fi is up
//       down <key> / up <key>  hold / release one key (up alone: release all),
//                               e.g. down shift, key enter, up shift
//       disarm | status
//   - BLE Nordic UART Service: same serial bridge, fallback channel.
//   - OTA: ArduinoOTA (espota), password in secrets.h.

#include <WiFi.h>
#include <ESPmDNS.h>
#include <ArduinoOTA.h>
#include <BLE.h>
#include "secrets.h"

#if CONFIG_IDF_TARGET_ESP32S3 && !ARDUINO_USB_MODE
#define HAS_HID 1
#include <USB.h>
#include <USBHIDKeyboard.h>
#include <Preferences.h>
#else
#define HAS_HID 0
#endif

#if CONFIG_IDF_TARGET_ESP32S3
static const char *HOSTNAME = "aspire-bridge";
#else
static const char *HOSTNAME = "aspire-c3";
#endif
static const char *FW_VERSION = "6";
static const size_t SCROLLBACK = 8192;

WiFiServer bridgeServer(23);
WiFiServer statusServer(24);
WiFiClient bridgeClient;
BLEStream bleSerial;  // Nordic UART Service

static uint8_t scroll[SCROLLBACK];
static size_t scrollPos = 0, scrollLen = 0;

static void scrollAppend(const uint8_t *d, size_t n) {
  for (size_t i = 0; i < n; i++) {
    scroll[scrollPos] = d[i];
    scrollPos = (scrollPos + 1) % SCROLLBACK;
    if (scrollLen < SCROLLBACK) scrollLen++;
  }
}

static void scrollReplay(WiFiClient &c) {
  size_t start = (scrollPos + SCROLLBACK - scrollLen) % SCROLLBACK;
  for (size_t i = 0; i < scrollLen;) {
    size_t idx = (start + i) % SCROLLBACK;
    size_t chunk = min(scrollLen - i, SCROLLBACK - idx);
    c.write(scroll + idx, chunk);
    i += chunk;
  }
}

// ---------------------------------------------------------------- keyboard --
#if HAS_HID
USBHIDKeyboard Keyboard;
WiFiServer keyServer(25);
WiFiClient keyClient;
String keyLine;
Preferences prefs;

volatile bool usbMounted = false;
volatile bool usbJustMounted = false;
static uint32_t usbMounts = 0;

String armCombo;          // persisted "arm" request
uint32_t armSeconds = 0;
String spamCombo;         // active spam
uint32_t spamUntil = 0, spamNext = 0;

struct KeyName { const char *name; uint8_t code; };
static const KeyName KEYS[] = {
  {"enter", KEY_RETURN}, {"return", KEY_RETURN}, {"esc", KEY_ESC}, {"escape", KEY_ESC},
  {"tab", KEY_TAB}, {"backspace", KEY_BACKSPACE}, {"delete", KEY_DELETE}, {"del", KEY_DELETE},
  {"insert", KEY_INSERT}, {"home", KEY_HOME}, {"end", KEY_END},
  {"pageup", KEY_PAGE_UP}, {"pagedown", KEY_PAGE_DOWN},
  {"up", KEY_UP_ARROW}, {"down", KEY_DOWN_ARROW}, {"left", KEY_LEFT_ARROW}, {"right", KEY_RIGHT_ARROW},
  {"space", ' '},
  {"f1", KEY_F1}, {"f2", KEY_F2}, {"f3", KEY_F3}, {"f4", KEY_F4}, {"f5", KEY_F5}, {"f6", KEY_F6},
  {"f7", KEY_F7}, {"f8", KEY_F8}, {"f9", KEY_F9}, {"f10", KEY_F10}, {"f11", KEY_F11}, {"f12", KEY_F12},
  {"ctrl", KEY_LEFT_CTRL}, {"shift", KEY_LEFT_SHIFT}, {"alt", KEY_LEFT_ALT},
  {"altgr", KEY_RIGHT_ALT}, {"ralt", KEY_RIGHT_ALT}, {"rctrl", KEY_RIGHT_CTRL}, {"rshift", KEY_RIGHT_SHIFT},
  {"gui", KEY_LEFT_GUI}, {"super", KEY_LEFT_GUI}, {"win", KEY_LEFT_GUI},
};

static int keyCode(String n) {
  n.toLowerCase();
  for (auto &k : KEYS) if (n == k.name) return k.code;
  if (n.length() == 1) return n[0];
  return -1;
}

// Press a "+"-separated combo, e.g. "ctrl+alt+delete". Returns false if unknown.
static bool pressCombo(const String &combo) {
  uint8_t codes[6]; int n = 0; int start = 0;
  while (start <= (int)combo.length() && n < 6) {
    int plus = combo.indexOf('+', start);
    String part = combo.substring(start, plus < 0 ? combo.length() : plus);
    int c = keyCode(part);
    if (c < 0) return false;
    codes[n++] = c;
    if (plus < 0) break;
    start = plus + 1;
  }
  for (int i = 0; i < n; i++) Keyboard.press(codes[i]);
  delay(40);
  Keyboard.releaseAll();
  delay(40);
  return true;
}

static void onUsbEvent(void *, esp_event_base_t base, int32_t id, void *) {
  if (base != ARDUINO_USB_EVENTS) return;
  // Only a real enumeration (SET_CONFIGURATION -> STARTED) counts as a new
  // laptop boot; suspend/resume happen on their own while the laptop is off.
  if (id == ARDUINO_USB_STARTED_EVENT) {
    usbJustMounted = true; usbMounts++; usbMounted = true;
  } else if (id == ARDUINO_USB_RESUME_EVENT) {
    usbMounted = true;
  } else if (id == ARDUINO_USB_STOPPED_EVENT || id == ARDUINO_USB_SUSPEND_EVENT) {
    usbMounted = false;
  }
}

static void startSpam(const String &combo, uint32_t seconds) {
  spamCombo = combo;
  spamUntil = millis() + seconds * 1000;
  spamNext = 0;
}

static String keyCommand(String line) {
  line.trim();
  int sp = line.indexOf(' ');
  String cmd = sp < 0 ? line : line.substring(0, sp);
  String arg = sp < 0 ? "" : line.substring(sp + 1);
  cmd.toLowerCase();
  if (cmd == "type") { Keyboard.print(arg); return "ok"; }
  if (cmd == "status") {
    return String("usb_mounted=") + (int)usbMounted + " mounts=" + usbMounts + " armed=" +
           (armSeconds ? armCombo + "/" + armSeconds + "s" : String("no")) +
           " spamming=" + (millis() < spamUntil ? spamCombo : String("no"));
  }
  if (cmd == "up" && arg.length() == 0) { Keyboard.releaseAll(); return "ok"; }
  if (cmd == "down" || cmd == "up") {
    String a = arg; a.trim();
    int c = keyCode(a);
    if (c < 0) return "err: unknown key " + a;
    if (cmd == "down") Keyboard.press(c); else Keyboard.release(c);
    return "ok";
  }
  if (cmd == "disarm") { armSeconds = 0; prefs.putUInt("armSec", 0); spamUntil = 0; return "ok"; }
  arg.trim();
  int sp2 = arg.indexOf(' ');
  String combo = sp2 < 0 ? arg : arg.substring(0, sp2);
  long num = sp2 < 0 ? 0 : arg.substring(sp2 + 1).toInt();
  if (combo.length() == 0) return "err: missing key";
  if (cmd == "key") {
    if (num <= 0) num = 1;
    for (long i = 0; i < num; i++) if (!pressCombo(combo)) return "err: unknown key " + combo;
    return "ok";
  }
  if (cmd == "spam" || cmd == "arm") {
    if (keyCode(combo.substring(combo.lastIndexOf('+') + 1)) < 0) return "err: unknown key " + combo;
    if (num <= 0) num = 10;
    if (cmd == "spam") { startSpam(combo, num); return "ok"; }
    armCombo = combo; armSeconds = num;
    prefs.putString("armCombo", combo); prefs.putUInt("armSec", num);
    return "ok: armed for next USB enumeration";
  }
  return "err: commands are key/type/down/up/spam/arm/disarm/status";
}

static void keyboardLoop(bool netUp) {
  if (usbJustMounted) {
    usbJustMounted = false;
    if (armSeconds) {
      startSpam(armCombo, armSeconds);
      armSeconds = 0;
      prefs.putUInt("armSec", 0);  // one-shot
    }
  }
  if (millis() < spamUntil && millis() >= spamNext) {
    if (usbMounted) pressCombo(spamCombo);
    spamNext = millis() + 150;
  }
  if (!netUp) return;
  if (keyServer.hasClient()) {
    if (keyClient) keyClient.stop();
    keyClient = keyServer.accept();
    keyLine = "";
  }
  while (keyClient && keyClient.connected() && keyClient.available()) {
    char c = keyClient.read();
    if (c == '\n') { keyClient.println(keyCommand(keyLine)); keyLine = ""; }
    else if (c != '\r' && keyLine.length() < 512) keyLine += c;
  }
}
#endif  // HAS_HID

// -------------------------------------------------------------------- net --
// The AP (with PMF) can refuse re-association with "come back later" after a
// reset, and the stack then stops trying; Arduino's autoReconnect does not
// recover from that. Restart the connection ourselves when down for 10 s.
static void wifiWatchdog() {
  static uint32_t downSince = 0;
  if (WiFi.status() == WL_CONNECTED) { downSince = 0; return; }
  if (downSince == 0) { downSince = millis(); return; }
  if (millis() - downSince > 10000) {
    WiFi.disconnect();
    WiFi.begin(WIFI_SSID, WIFI_PASS);
    downSince = millis();
  }
}

static bool netUp = false;

static void onNetUp() {
  MDNS.begin(HOSTNAME);
  MDNS.addService("telnet", "tcp", 23);
  ArduinoOTA.setHostname(HOSTNAME);
  ArduinoOTA.setPassword(OTA_PASS);
  ArduinoOTA.begin();
  bridgeServer.begin();
  bridgeServer.setNoDelay(true);
  statusServer.begin();
#if HAS_HID
  keyServer.begin();
  keyServer.setNoDelay(true);
#endif
  netUp = true;
}

void setup() {
#if HAS_HID
  // Never let line-state games on the laptop (getty toggling DTR/RTS, a 1200
  // baud open) reboot us into the ROM bootloader. Reflash via OTA instead.
  Serial.enableReboot(false);
  prefs.begin("bridge", false);
  armCombo = prefs.getString("armCombo", "");
  armSeconds = prefs.getUInt("armSec", 0);
  USB.onEvent(onUsbEvent);
  USB.productName("aspire-bridge");
  Keyboard.begin();
  USB.begin();
#endif
  Serial.begin(115200);
  Serial.setTxTimeoutMs(0);  // never block when nobody on the laptop reads

  WiFi.mode(WIFI_STA);
  WiFi.setHostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.setSleep(true);  // required while BLE is active (coexistence)
#ifdef BRIDGE_DEBUG
  WiFi.onEvent([](WiFiEvent_t, WiFiEventInfo_t info) {
    Serial.printf("[dbg] disconnected reason=%d\n", info.wifi_sta_disconnected.reason);
  }, ARDUINO_EVENT_WIFI_STA_DISCONNECTED);
#endif
  WiFi.begin(WIFI_SSID, WIFI_PASS);
  bleSerial.begin(HOSTNAME);
}

void loop() {
  wifiWatchdog();
  if (!netUp && WiFi.status() == WL_CONNECTED) onNetUp();
  if (netUp) ArduinoOTA.handle();

  // New bridge client replaces the old one.
  if (netUp && bridgeServer.hasClient()) {
    WiFiClient c = bridgeServer.accept();
    if (bridgeClient) bridgeClient.stop();
    bridgeClient = c;
    bridgeClient.setNoDelay(true);
    scrollReplay(bridgeClient);
  }

  // Status port: one line, then close.
  if (netUp && statusServer.hasClient()) {
    WiFiClient s = statusServer.accept();
    s.printf("%s v%s up=%lus ip=%s rssi=%d ble=%d tcp=%d scrollback=%u heap=%u",
             HOSTNAME, FW_VERSION, millis() / 1000, WiFi.localIP().toString().c_str(), WiFi.RSSI(),
             (int)bleSerial.isConnected(), (int)(bool)bridgeClient.connected(),
             (unsigned)scrollLen, ESP.getFreeHeap());
#if HAS_HID
    s.printf(" %s\n", keyCommand("status").c_str());
#else
    s.printf(" usb_plugged=%d\n", (int)Serial.isPlugged());
#endif
    s.stop();
  }

  // Laptop -> TCP + BLE (+ scrollback)
  uint8_t buf[256];
  int n = Serial.available();
  if (n > 0) {
    n = Serial.read(buf, min(n, (int)sizeof(buf)));
    if (n > 0) {
      scrollAppend(buf, n);
      if (bridgeClient && bridgeClient.connected()) bridgeClient.write(buf, n);
      if (bleSerial.isConnected()) bleSerial.write(buf, n);
    }
  }

  // TCP -> laptop
  if (bridgeClient && bridgeClient.connected()) {
    int m = bridgeClient.available();
    if (m > 0) {
      m = bridgeClient.read(buf, min(m, (int)sizeof(buf)));
      if (m > 0) Serial.write(buf, m);
    }
  }

  // BLE -> laptop
  while (bleSerial.available()) {
    int c = bleSerial.read();
    if (c >= 0) Serial.write((uint8_t)c);
  }

#if HAS_HID
  keyboardLoop(netUp);
#endif

#ifdef BRIDGE_DEBUG
  // Debug builds only: the laptop's getty would read this as input.
  static uint32_t lastDbg = 0;
  if (millis() - lastDbg > 2000) {
    lastDbg = millis();
    Serial.printf("[dbg] wifi=%d ip=%s rssi=%d ch=%d ble=%d\n", (int)WiFi.status(),
                  WiFi.localIP().toString().c_str(), WiFi.RSSI(), WiFi.channel(),
                  (int)bleSerial.isConnected());
  }
#endif
  delay(1);
}
