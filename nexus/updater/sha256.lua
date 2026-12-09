-- Pure Lua SHA-256 for CC:Tweaked (requires the standard bit32 library).
-- Based on the SHA-256 specification (FIPS 180-4).
local bit = bit32
assert(bit, "Nexus SHA-256 requires bit32")
local band, bxor, bnot = bit.band, bit.bxor, bit.bnot
local rshift, rrotate = bit.rshift, bit.rrotate
local K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
}
local function add(...) local s=0; for i=1,select("#", ...) do s=s+select(i, ...) end; return s % 4294967296 end
local function be32(n) return string.char(band(rshift(n,24),255),band(rshift(n,16),255),band(rshift(n,8),255),band(n,255)) end
local function word(s,i) local a,b,c,d=s:byte(i,i+3); return ((a*256+b)*256+c)*256+d end
local function digest(message)
  local bitLen = #message * 8
  local pad = "\128" .. string.rep("\0", (55 - #message) % 64)
  local high = math.floor(bitLen / 4294967296)
  local low = bitLen % 4294967296
  local data = message .. pad .. be32(high) .. be32(low)
  local H = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19}
  for offset=1,#data,64 do
    local W={}
    local block=data:sub(offset,offset+63)
    for i=0,15 do W[i]=word(block,i*4+1) end
    for i=16,63 do
      local x,y=W[i-15],W[i-2]
      local s0=bxor(rrotate(x,7),rrotate(x,18),rshift(x,3))
      local s1=bxor(rrotate(y,17),rrotate(y,19),rshift(y,10))
      W[i]=add(W[i-16],s0,W[i-7],s1)
    end
    local a,b,c,d,e,f,g,h=table.unpack(H)
    for i=0,63 do
      local S1=bxor(rrotate(e,6),rrotate(e,11),rrotate(e,25))
      local ch=bxor(band(e,f),band(bnot(e),g))
      local t1=add(h,S1,ch,K[i+1],W[i])
      local S0=bxor(rrotate(a,2),rrotate(a,13),rrotate(a,22))
      local maj=bxor(band(a,b),band(a,c),band(b,c))
      local t2=add(S0,maj)
      h,g,f,e,d,c,b,a=g,f,e,add(d,t1),c,b,a,add(t1,t2)
    end
    H={add(H[1],a),add(H[2],b),add(H[3],c),add(H[4],d),add(H[5],e),add(H[6],f),add(H[7],g),add(H[8],h)}
  end
  local out={}; for i=1,8 do out[i]=string.format("%08x",H[i]) end
  return table.concat(out)
end
return { digest=digest }
