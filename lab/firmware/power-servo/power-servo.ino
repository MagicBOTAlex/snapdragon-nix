// aspire-power: ESP32-C6 Super Mini (MakerGO variant) + hobby servo on D4 (GPIO4)
// that presses the Acer Aspire 14's power button.
//
// The same line commands work on USB serial (115200) and on Wi-Fi TCP :25:
//   angle <deg>     move to an angle (0-180) and hold it     (tuning)
//   us <pulse>      move to a raw pulse width in µs, 500-2500 (fine tuning)
//   push [deg]      save "button pressed" position (current one if no arg)
//   rest [deg]      save "button released" position (current one if no arg)
//   press [ms]      rest -> push for ms (default 400) -> rest, then let go
//   hold <ms>       same, long (e.g. 8000 to force power-off)
//   off             stop driving the servo (it goes limp)
//   status
// Safety: the servo is never driven at boot, and press/hold refuse to run
// until both positions are saved (stored in NVS, survive reboots/OTA).
// TCP :24 prints one status line. OTA via ArduinoOTA (espota).

#include <WiFi.h>
#include <ESPmDNS.h>
#include <ArduinoOTA.h>
#include <Preferences.h>
#include "secrets.h"

static const char *HOSTNAME = "aspire-power";
static const char *FW_VERSION = "4";
static const uint8_t SERVO_PIN = D4;  // C6 Super Mini: GPIO4
static const uint32_t PWM_FREQ = 50, PWM_BITS = 14;
static const int US_MIN = 500, US_MAX = 2500;  // 0..180 deg on typical servos

Preferences prefs;
WiFiServer cmdServer(25), statusServer(24);
WiFiClient cmdClient;
String serialLine, tcpLine;

int restUs = -1, pushUs = -1;  // saved positions (-1 = not set)
int curUs = -1;                // last commanded pulse (-1 = not driving)
uint32_t presses = 0;
uint32_t lastActivity = 0;     // millis() of the last command (for auto-release)
static const uint32_t RELEASE_AFTER_MS = 15000;  // park the arm, then let it go limp

static int degToUs(float d) { return US_MIN + (int)((US_MAX - US_MIN) * d / 180.0f + 0.5f); }
static float usToDeg(int us) { return (us - US_MIN) * 180.0f / (US_MAX - US_MIN); }

static void servoUs(int us) {
  us = constrain(us, US_MIN, US_MAX);
  if (curUs < 0) ledcAttach(SERVO_PIN, PWM_FREQ, PWM_BITS);
  ledcWrite(SERVO_PIN, (uint32_t)((uint64_t)us * ((1 << PWM_BITS) - 1) * PWM_FREQ / 1000000));
  curUs = us;
}

static void servoOff() {
  if (curUs >= 0) { ledcDetach(SERVO_PIN); pinMode(SERVO_PIN, INPUT); }
  curUs = -1;
}

static String posStr(int us) {
  if (us < 0) return "unset";
  return String(us) + "us/" + String(usToDeg(us), 1) + "deg";
}

static String status() {
  return String(HOSTNAME) + " v" + FW_VERSION + " up=" + (millis() / 1000) + "s ip=" +
         WiFi.localIP().toString() + " rssi=" + WiFi.RSSI() + " rest=" + posStr(restUs) +
         " push=" + posStr(pushUs) + " now=" + (curUs < 0 ? String("off") : posStr(curUs)) +
         " presses=" + presses;
}

// Blocking on purpose: nothing else should happen while the button is held.
// v4: travel time is proportional to the distance (a loaded arm needs longer
// than 300 ms), and the arm is left parked on `rest` afterwards instead of
// going limp immediately, so consecutive presses start from a known position.
static uint32_t settleMs(int fromUs, int toUs) {
  int deg = abs(toUs - fromUs) * 180 / (US_MAX - US_MIN);
  return 250 + (uint32_t)deg * 10;  // ~10 ms per degree, 250 ms floor
}

static String doPress(uint32_t ms) {
  if (restUs < 0 || pushUs < 0) return "err: save both positions first (rest / push)";
  uint32_t up = settleMs(curUs < 0 ? restUs : curUs, restUs);
  uint32_t down = settleMs(restUs, pushUs);
  servoUs(restUs); delay(up);
  servoUs(pushUs); delay(ms);
  servoUs(restUs); delay(down);
  presses++;
  prefs.putUInt("presses", presses);
  lastActivity = millis();
  return "ok: pressed " + String(ms) + "ms (settle " + String(up) + "/" + String(down) + "ms)";
}

static String command(String line) {
  line.trim();
  int sp = line.indexOf(' ');
  String cmd = sp < 0 ? line : line.substring(0, sp);
  String arg = sp < 0 ? "" : line.substring(sp + 1);
  cmd.toLowerCase(); arg.trim();
  if (cmd == "" ) return "";
  if (cmd == "status") return status();
  if (cmd == "angle") {
    if (arg == "") return "err: angle <0-180>";
    servoUs(degToUs(arg.toFloat())); lastActivity = millis();
    return "ok now=" + posStr(curUs);
  }
  if (cmd == "us") {
    if (arg == "") return "err: us <500-2500>";
    servoUs(arg.toInt()); lastActivity = millis();
    return "ok now=" + posStr(curUs);
  }
  if (cmd == "push" || cmd == "rest") {
    int us = arg != "" ? degToUs(arg.toFloat()) : curUs;
    if (us < 0) return "err: move there first (angle/us) or give a degree";
    us = constrain(us, US_MIN, US_MAX);
    if (cmd == "push") { pushUs = us; prefs.putInt("push", us); }
    else { restUs = us; prefs.putInt("rest", us); }
    return "ok " + cmd + "=" + posStr(us);
  }
  if (cmd == "press") return doPress(arg != "" ? arg.toInt() : 400);
  if (cmd == "hold") {
    if (arg == "") return "err: hold <ms>";
    return doPress(arg.toInt());
  }
  if (cmd == "off") { servoOff(); return "ok: servo released"; }
  return "err: commands are angle/us/push/rest/press/hold/off/status";
}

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

void setup() {
  pinMode(SERVO_PIN, INPUT);  // not driven until asked
  Serial.begin(115200);
  Serial.setTxTimeoutMs(0);
  prefs.begin("power", false);
  restUs = prefs.getInt("rest", -1);
  pushUs = prefs.getInt("push", -1);
  presses = prefs.getUInt("presses", 0);
  lastActivity = millis();
  WiFi.mode(WIFI_STA);
  WiFi.setHostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
}

void loop() {
  wifiWatchdog();
  // Parked arm: keep it at `rest` briefly so the next press starts from a known
  // position, then release it to avoid holding torque (and heat) forever.
  if (curUs >= 0 && millis() - lastActivity > RELEASE_AFTER_MS) servoOff();
  if (!netUp && WiFi.status() == WL_CONNECTED) {
    MDNS.begin(HOSTNAME);
    ArduinoOTA.setHostname(HOSTNAME);
    ArduinoOTA.setPassword(OTA_PASS);
    ArduinoOTA.onStart([]() { servoOff(); });
    ArduinoOTA.begin();
    cmdServer.begin(); cmdServer.setNoDelay(true);
    statusServer.begin();
    netUp = true;
    Serial.println("[aspire-power] wifi up: " + WiFi.localIP().toString());
  }
  if (netUp) ArduinoOTA.handle();

  while (Serial.available()) {
    char c = Serial.read();
    if (c == '\n' || c == '\r') {
      if (serialLine.length()) { Serial.println(command(serialLine)); serialLine = ""; }
    } else if (serialLine.length() < 128) serialLine += c;
  }

  if (netUp && statusServer.hasClient()) {
    WiFiClient s = statusServer.accept();
    s.println(status());
    s.stop();
  }
  if (netUp && cmdServer.hasClient()) {
    if (cmdClient) cmdClient.stop();
    cmdClient = cmdServer.accept();
    tcpLine = "";
  }
  while (cmdClient && cmdClient.connected() && cmdClient.available()) {
    char c = cmdClient.read();
    if (c == '\n') { cmdClient.println(command(tcpLine)); tcpLine = ""; }
    else if (c != '\r' && tcpLine.length() < 128) tcpLine += c;
  }
  delay(2);
}
