const assert = require('node:assert/strict');
const decode28 = bytes => {
  let v = bytes[0]*2097152 + bytes[1]*16384 + bytes[2]*128 + bytes[3];
  if (v >= 134217728) v -= 268435456;
  return v;
};
const encode28 = value => {
  let v = value < 0 ? 268435456 + value : value;
  return [Math.floor(v/2097152), Math.floor(v/16384)%128, Math.floor(v/128)%128, v%128];
};
for (const n of [0, 1, 127, 128, 16384, 0x1234567, -1, -1234567, -134217728]) {
  assert.equal(decode28(encode28(n)), n);
}
const checksum = bytes => bytes.reduce((a,b)=>a+b,0)&127;
const data = Array.from({length:200},(_,i)=>(i*17)%128);
const packet = [0xF0,0x00,0x01,0x38,0x00,0x6D,0x21,0,...data,checksum(data),0xF7];
assert.equal(packet.length,210);
assert.equal(checksum(packet.slice(8,208)),packet[208]);
const effectOn = v => v >= 64;
assert.equal(effectOn(1),false);
assert.equal(effectOn(63),false);
assert.equal(effectOn(64),true);
assert.equal(effectOn(127),true);
assert.equal(Math.ceil(472/25),19);
console.log('V1.4.2 protocol smoke tests passed: 28-bit packing, SysEx packet size/checksum, CC thresholds, 19-packet preset span.');
