#include <Arduino.h>
#include <NimBLEDevice.h>
#include <Preferences.h>
#include <esp_system.h>
#include <esp_timer.h>
#include <mbedtls/ecp.h>
#include <mbedtls/ecdsa.h>
#include <mbedtls/sha256.h>
#include <mbedtls/platform_util.h>
#include <array>
#include <vector>
#include <cstring>
#include "authorized_keys.h"

// Laboratory output only; not a production door controller.
constexpr int LED_PIN = 4;
constexpr int RELAY_PIN = 5;
constexpr uint32_t TTL_MS = 10000;
constexpr uint16_t NO_CONN = 0xffff;
constexpr char READER_ID[] = "door-01";
constexpr char SVC[] = "F1A10000-0EC0-4E22-A07D-515E8A6C0001";
constexpr char CMD[] = "F1A10000-0EC0-4E22-A07D-515E8A6C0002";
constexpr char CHALLENGE[] = "F1A10000-0EC0-4E22-A07D-515E8A6C0003";
constexpr char RESULT[] = "F1A10000-0EC0-4E22-A07D-515E8A6C0004";
static mbedtls_ecp_keypair readerKey;
static NimBLECharacteristic *challengeChr, *resultChr;
static esp_timer_handle_t pulseTimer = nullptr;
static uint16_t owner = NO_CONN;
static uint32_t issued = 0;
static unsigned helloIndex = 0, proofIndex = 0;
static bool live = false;
static std::array<uint8_t,32> clientNonce{};
static std::array<uint8_t,36> challengeBody{};
static std::array<uint8_t,64> proof{};
static const uint8_t zero = 0;

static int rng(void*, unsigned char* out, size_t n) { esp_fill_random(out,n); return 0; }
static int nibble(char c) {
    if(c >= '0' && c <= '9') return c-'0';
    if(c >= 'a' && c <= 'f') return c-'a'+10;
    if(c >= 'A' && c <= 'F') return c-'A'+10;
    return -1;
}
static bool parsePublic(const char* hex, uint8_t out[65]) {
    if(strlen(hex) != 130) return false;
    for(size_t i=0;i<65;i++) {
        int a=nibble(hex[i*2]),b=nibble(hex[i*2+1]);
        if(a<0 || b<0) return false;
        out[i]=(a<<4)|b;
    }
    return out[0]==4;
}
static bool loadReaderKey() {
    Preferences prefs;
    if(!prefs.begin("onekey-lab",false)) return false;
    mbedtls_ecp_keypair_init(&readerKey);
    uint8_t raw[32]{};
    bool ok = false;
    if(prefs.isKey("private")) {
        // Never silently regenerate a corrupt identity.
        ok = prefs.getBytesLength("private")==sizeof(raw) &&
             prefs.getBytes("private",raw,sizeof(raw))==sizeof(raw) &&
             mbedtls_ecp_group_load(&readerKey.grp,MBEDTLS_ECP_DP_SECP256R1)==0 &&
             mbedtls_mpi_read_binary(&readerKey.d,raw,sizeof(raw))==0 &&
             mbedtls_ecp_check_privkey(&readerKey.grp,&readerKey.d)==0 &&
             mbedtls_ecp_mul(&readerKey.grp,&readerKey.Q,&readerKey.d,&readerKey.grp.G,rng,nullptr)==0;
    } else {
        ok = mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1,&readerKey,rng,nullptr)==0 &&
             mbedtls_mpi_write_binary(&readerKey.d,raw,sizeof(raw))==0 &&
             prefs.putBytes("private",raw,sizeof(raw))==sizeof(raw);
    }
    mbedtls_platform_zeroize(raw,sizeof(raw)); prefs.end();
    if(!ok) return false;
    uint8_t pub[65]; size_t n=0;
    if(mbedtls_ecp_point_write_binary(&readerKey.grp,&readerKey.Q,MBEDTLS_ECP_PF_UNCOMPRESSED,&n,pub,sizeof(pub)) || n!=65) return false;
    Serial.print("READER_PUBLIC_HEX=");
    for(size_t i=0;i<n;i++) Serial.printf("%02x",pub[i]);
    Serial.println();
    return true;
}
static std::vector<uint8_t> message(const char* role, int status=-1) {
    std::vector<uint8_t> v;
    const char prefix[]="OneKey/v1/";
    v.insert(v.end(),prefix,prefix+strlen(prefix));
    v.insert(v.end(),role,role+strlen(role)); v.push_back(0);
    v.insert(v.end(),READER_ID,READER_ID+strlen(READER_ID));
    v.insert(v.end(),clientNonce.begin(),clientNonce.end());
    v.insert(v.end(),challengeBody.begin(),challengeBody.end());
    if(status>=0) v.push_back(static_cast<uint8_t>(status));
    return v;
}
static bool sign(const std::vector<uint8_t>& msg,uint8_t raw[64]) {
    uint8_t hash[32]; mbedtls_mpi r,s; mbedtls_mpi_init(&r); mbedtls_mpi_init(&s);
    bool ok=mbedtls_sha256_ret(msg.data(),msg.size(),hash,0)==0 &&
      mbedtls_ecdsa_sign(&readerKey.grp,&r,&s,&readerKey.d,hash,sizeof(hash),rng,nullptr)==0 &&
      mbedtls_mpi_write_binary(&r,raw,32)==0 && mbedtls_mpi_write_binary(&s,raw+32,32)==0;
    mbedtls_mpi_free(&r); mbedtls_mpi_free(&s); return ok;
}
static bool verifyAllowed(const std::vector<uint8_t>& msg) {
    uint8_t hash[32];
    if(mbedtls_sha256_ret(msg.data(),msg.size(),hash,0)) return false;
    mbedtls_ecp_group grp; mbedtls_ecp_point q; mbedtls_mpi r,s;
    mbedtls_ecp_group_init(&grp); mbedtls_ecp_point_init(&q); mbedtls_mpi_init(&r); mbedtls_mpi_init(&s);
    bool valid=false;
    if(mbedtls_ecp_group_load(&grp,MBEDTLS_ECP_DP_SECP256R1)==0 &&
       mbedtls_mpi_read_binary(&r,proof.data(),32)==0 && mbedtls_mpi_read_binary(&s,proof.data()+32,32)==0) {
        for(const char* hex:AUTH_KEYS_HEX) {
            uint8_t pub[65];
            if(!parsePublic(hex,pub)) continue;
            if(mbedtls_ecp_point_read_binary(&grp,&q,pub,sizeof(pub))==0 &&
               mbedtls_ecp_check_pubkey(&grp,&q)==0 &&
               mbedtls_ecdsa_verify(&grp,hash,sizeof(hash),&q,&r,&s)==0) { valid=true; break; }
        }
    }
    mbedtls_mpi_free(&r); mbedtls_mpi_free(&s); mbedtls_ecp_point_free(&q); mbedtls_ecp_group_free(&grp);
    return valid;
}
static void outputOff(void*) {
    digitalWrite(LED_PIN,LOW);
#ifdef ONEKEY_TEST_RELAY
    digitalWrite(RELAY_PIN,LOW);
#endif
}
static bool pulseOutput() {
    if(!pulseTimer || esp_timer_is_active(pulseTimer)) return false;
    if(esp_timer_start_once(pulseTimer,1000000)!=ESP_OK) return false;
    digitalWrite(LED_PIN,HIGH);
#ifdef ONEKEY_TEST_RELAY
    digitalWrite(RELAY_PIN,HIGH);
#endif
    return true;
}
static void resetSession() {
    live=false; helloIndex=0; proofIndex=0;
    clientNonce.fill(0); challengeBody.fill(0); proof.fill(0);
    challengeChr->setValue(&zero,1); resultChr->setValue(&zero,1);
}
static bool fresh() { return live && uint32_t(millis()-issued)<TTL_MS; }
static void makeChallenge() {
    issued=millis();
    for(int i=0;i<4;i++) challengeBody[i]=(issued>>(24-8*i))&0xff;
    esp_fill_random(challengeBody.data()+4,32);
    uint8_t packet[100]; memcpy(packet,challengeBody.data(),36);
    if(!sign(message("reader"),packet+36)) { resetSession(); return; }
    challengeChr->setValue(packet,sizeof(packet)); live=true;
}
static void finishProof() {
    bool accepted=fresh(); live=false; // consume before verification and before output
    accepted=accepted && verifyAllowed(message("open")) && uint32_t(millis()-issued)<TTL_MS;
    uint8_t result[65]; result[0]=accepted ? 1:0;
    if(!sign(message("result",result[0]),result+1)) { resetSession(); return; }
    if(accepted && !pulseOutput()) {
        accepted=false; result[0]=0;
        if(!sign(message("result",0),result+1)) { resetSession(); return; }
    }
    resultChr->setValue(result,sizeof(result));
    proof.fill(0);
    Serial.println(accepted ? "OPEN_LAB" : "DENY_LAB");
}
class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* server,ble_gap_conn_desc* desc) override {
        if(owner!=NO_CONN) { server->disconnect(desc->conn_handle); return; }
        owner=desc->conn_handle; resetSession();
    }
    void onDisconnect(NimBLEServer* server,ble_gap_conn_desc* desc) override {
        if(owner==desc->conn_handle) { owner=NO_CONN; resetSession(); server->startAdvertising(); }
    }
};
class CommandCallbacks : public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* c,ble_gap_conn_desc* desc) override {
        if(desc->conn_handle!=owner) return;
        auto bytes=c->getValue();
        if(bytes.size()!=18) { resetSession(); return; }
        auto p=bytes.data();
        if(p[0]==1) {
            if(p[1]==0) resetSession();
            if(p[1]!=helloIndex || helloIndex>=2) { resetSession(); return; }
            memcpy(clientNonce.data()+16*helloIndex,p+2,16);
            if(++helloIndex==2) makeChallenge();
        } else if(p[0]==2) {
            if(!fresh() || p[1]!=proofIndex || proofIndex>=4) { resetSession(); return; }
            memcpy(proof.data()+16*proofIndex,p+2,16);
            if(++proofIndex==4) finishProof();
        } else resetSession();
    }
};
static void halt(const char* reason) {
    Serial.println(reason); outputOff(nullptr);
    while(true) delay(1000);
}
void setup() {
    pinMode(LED_PIN,OUTPUT);
#ifdef ONEKEY_TEST_RELAY
    pinMode(RELAY_PIN,OUTPUT);
#endif
    outputOff(nullptr); Serial.begin(115200); delay(500);
    esp_timer_create_args_t args{}; args.callback=outputOff; args.name="labPulse";
    if(esp_timer_create(&args,&pulseTimer)!=ESP_OK) halt("TIMER ERROR");
    NimBLEDevice::init("OneKey-Lab"); // controller enabled before using hardware RNG
    if(!loadReaderKey()) halt("READER KEY ERROR");
    auto server=NimBLEDevice::createServer();
    server->advertiseOnDisconnect(false);
    server->setCallbacks(new ServerCallbacks());
    auto service=server->createService(SVC);
    auto command=service->createCharacteristic(CMD,NIMBLE_PROPERTY::WRITE,18);
    challengeChr=service->createCharacteristic(CHALLENGE,NIMBLE_PROPERTY::READ,100);
    resultChr=service->createCharacteristic(RESULT,NIMBLE_PROPERTY::READ,65);
    command->setCallbacks(new CommandCallbacks()); resetSession();
    service->start(); auto ad=NimBLEDevice::getAdvertising();
    ad->addServiceUUID(SVC); ad->setScanResponse(false); ad->start();
    Serial.println("OneKey laboratory reader ready");
}
void loop() { delay(20); }
