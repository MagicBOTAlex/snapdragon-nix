// uart-bridge: ESP32-S3 (or C3) firmware that forwards a hardware UART to
// TCP :23, so a laptop's debug UART can be read from the dev host.
//
// Wiring to the Acer Aspire 14 AI debug header (uart21, 0x894000):
//   laptop UART TX (TLMM gpio86) -> ESP RX  (default 18 on S3, 20 on C3)
//   laptop UART RX (TLMM gpio87) -> ESP TX  (default 17 on S3, 21 on C3)
//   GND -> GND   (do NOT connect 3V3; both boards are powered)
//
// TCP :23 streams UART bytes both ways; :24 prints a status line.
#include <WiFi.h>
#include "secrets.h"

#if CONFIG_IDF_TARGET_ESP32C3
static const int PIN_RX = 20, PIN_TX = 21;
#else
static const int PIN_RX = 18, PIN_TX = 17;
#endif

static const char *HOSTNAME = "aspire-uart";
static const uint32_t BAUD = 115200;

WiFiServer cmdServer(23), statusServer(24);
WiFiClient client;

void setup() {
  Serial.begin(115200);
  Serial1.begin(BAUD, SERIAL_8N1, PIN_RX, PIN_TX);
  WiFi.mode(WIFI_STA);
  WiFi.setHostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
}

void loop() {
  static bool up = false;
  if (!up && WiFi.status() == WL_CONNECTED) {
    cmdServer.begin();
    cmdServer.setNoDelay(true);
    statusServer.begin();
    up = true;
  }

  if (statusServer.hasClient()) {
    WiFiClient s = statusServer.accept();
    s.printf("%s ip=%s rssi=%d rx=%d tx=%d\n", HOSTNAME,
             WiFi.localIP().toString().c_str(), WiFi.RSSI(), PIN_RX, PIN_TX);
    s.stop();
  }

  if (cmdServer.hasClient()) {
    if (client) client.stop();
    client = cmdServer.accept();
    client.setNoDelay(true);
  }

  if (client && client.connected()) {
    while (client.available()) Serial1.write(client.read());
    while (Serial1.available()) client.write(Serial1.read());
  }
  delay(1);
}
