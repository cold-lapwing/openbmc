// 4-pin PWM fan test for Arduino Uno / Nano (ATmega328P, 16 MHz)
// Blue (PWM) -> D9, Green (TACH) -> D2, 12 V supply negative -> Arduino GND
// Open Serial Monitor at 115200 baud and send a number from 0 to 100.

const byte PWM_PIN = 9;    // Timer1 output OC1A
const byte TACH_PIN = 2;   // external interrupt pin
const unsigned int TOP_VALUE = 639;  // 16 MHz / 640 = 25 kHz

volatile unsigned long pulses = 0;
volatile unsigned long lastPulseUs = 0;
int speedPercent = 100;
unsigned long lastReportMs = 0;

void countPulse() {
  unsigned long now = micros();
  if (now - lastPulseUs > 2000) {  // ignore noise spikes
    pulses++;
    lastPulseUs = now;
  }
}

void setSpeed(int percent) {
  speedPercent = constrain(percent, 0, 100);
  OCR1A = (unsigned long)speedPercent * TOP_VALUE / 100;
}

void setup() {
  Serial.begin(115200);
  Serial.setTimeout(100);

  pinMode(PWM_PIN, OUTPUT);
  pinMode(TACH_PIN, INPUT_PULLUP);  // replaces an external pull-up

  // Timer1: fast PWM, TOP = ICR1, no prescaler, non-inverting on D9
  TCCR1A = _BV(COM1A1) | _BV(WGM11);
  TCCR1B = _BV(WGM13) | _BV(WGM12) | _BV(CS10);
  ICR1 = TOP_VALUE;
  setSpeed(100);

  attachInterrupt(digitalPinToInterrupt(TACH_PIN), countPulse, FALLING);
  Serial.println(F("Send a speed from 0 to 100"));
}

void loop() {
  if (Serial.available()) {
    String line = Serial.readStringUntil('\n');
    line.trim();
    if (line.length() > 0 && isDigit(line[0])) {
      setSpeed(line.toInt());
    }
  }

  unsigned long elapsed = millis() - lastReportMs;
  if (elapsed >= 1000) {
    noInterrupts();
    unsigned long count = pulses;
    pulses = 0;
    interrupts();
    lastReportMs += elapsed;

    unsigned long rpm = count * 30000UL / elapsed;  // 2 pulses per revolution
    Serial.print(F("PWM="));
    Serial.print(speedPercent);
    Serial.print(F("%  RPM="));
    Serial.println(rpm);
  }
}
