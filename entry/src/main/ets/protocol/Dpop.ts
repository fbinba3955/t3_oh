import asset from '@ohos.security.asset'
import cryptoFramework from '@ohos.security.cryptoFramework'
import url from '@ohos.url'
import util from '@ohos.util'

/** 一个安装实例只持有一对证明密钥。请求头里只放公钥，私钥由系统密码框架用于签名。 */
interface DeviceKey {
  pair: cryptoFramework.KeyPair
  header: string
  thumbprint: string
}

// 并发的首次登录、主机发现和重连必须得到同一公钥。系统锁定时加载失败，解锁后允许重试。
let pendingKey: Promise<DeviceKey> | undefined
const encoder = new util.TextEncoder()
const base64 = new util.Base64Helper()
const signatureAlgorithm = 'ECC256|SHA256'

/** JWT 和公钥指纹均使用无填充的 Base64URL。 */
function encode(bytes: Uint8Array): string {
  return base64.encodeToStringSync(bytes, util.Type.BASIC_URL_SAFE).replace(/=+$/, '')
}

/** 对令牌或 RFC 7638 公钥 JSON 的 UTF-8 原文计算摘要。 */
async function digest(text: string): Promise<string> {
  const md = cryptoFramework.createMd('SHA256')
  await md.update({ data: encoder.encodeInto(text) })
  return encode((await md.digest()).data)
}

/** JWK 公钥坐标和 ES256 签名分量都要求固定 32 字节的大端编码。 */
function field(value: bigint): Uint8Array {
  const hex = value.toString(16).padStart(64, '0')
  if (!/^[0-9a-f]{64}$/.test(hex)) throw new Error('设备签名数据格式无效')
  const result = new Uint8Array(32)
  for (let i = 0; i < result.length; i++) result[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16)
  return result
}

/** 使用独立别名，与已配对主机的会话凭据分开存放。 */
function keyQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map()
  query.set(asset.Tag.ALIAS, encoder.encodeInto('t3.harmonyos.dpop.p256.v1'))
  return query
}

/** 单个加密条目原子保存两个 DER 对象。前两个字节表示公钥长度，剩余部分为私钥。 */
async function savePair(pair: cryptoFramework.KeyPair): Promise<void> {
  const publicDer = pair.pubKey.getEncoded().data
  const privateDer = pair.priKey.getEncoded().data
  const record = new Uint8Array(2 + publicDer.length + privateDer.length)
  try {
    new DataView(record.buffer).setUint16(0, publicDer.length)
    record.set(publicDer, 2)
    record.set(privateDer, 2 + publicDer.length)
    const query = keyQuery()
    query.set(asset.Tag.SECRET, record)
    query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED)
    query.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER)
    query.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.THROW_ERROR)
    await asset.add(query)
  } finally {
    privateDer.fill(0)
    record.fill(0)
  }
}

/** 仅在明确未查到密钥时允许创建，读取失败或数据损坏不能静默更换账号已绑定的密钥。 */
async function readPair(): Promise<cryptoFramework.KeyPair | undefined> {
  const query = keyQuery()
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
  let records: asset.AssetMap[]
  try {
    records = await asset.query(query)
  } catch (error) {
    if ((error as { code: number }).code === asset.ErrorCode.NOT_FOUND) return undefined
    throw error
  }
  if (!records.length) return undefined
  const record = records[0].get(asset.Tag.SECRET) as Uint8Array
  if (!record || record.length < 4) throw new Error('设备授权密钥不可读')
  try {
    const end = 2 + new DataView(record.buffer, record.byteOffset, record.byteLength).getUint16(0)
    if (end <= 2 || end >= record.length) throw new Error('设备授权密钥格式无效')
    const keys = cryptoFramework.createAsyKeyGenerator('ECC256')
    const pair = await keys.convertKey({ data: record.subarray(2, end) }, { data: record.subarray(end) })
    // 与官方移动端一致，用一次本地签名和验签确认公私钥匹配。
    const check = { data: encoder.encodeInto('t3code dpop key check') }
    const signer = cryptoFramework.createSign(signatureAlgorithm)
    await signer.init(pair.priKey)
    const verifier = cryptoFramework.createVerify(signatureAlgorithm)
    await verifier.init(pair.pubKey)
    if (!await verifier.verify(check, await signer.sign(check))) throw new Error('设备授权密钥不匹配')
    return pair
  } finally {
    record.fill(0)
  }
}

/** 多进程同时首次授权时，使用已经写入 AssetStore 的密钥，绝不覆盖。 */
async function loadPair(): Promise<cryptoFramework.KeyPair> {
  const saved = await readPair()
  if (saved) return saved
  const pair = await cryptoFramework.createAsyKeyGenerator('ECC256').generateKeyPair()
  try {
    await savePair(pair)
    return pair
  } catch (error) {
    pair.priKey.clearMem()
    if ((error as { code: number }).code === asset.ErrorCode.DUPLICATED) {
      const stored = await readPair()
      if (stored) return stored
    }
    throw error
  }
}

/** RFC 7638 公钥指纹严格采用 crv、kty、x、y 的字典序。 */
async function loadDeviceKey(): Promise<DeviceKey> {
  const pair = await loadPair()
  const item = cryptoFramework.AsyKeySpecItem
  const jwk = {
    crv: 'P-256', kty: 'EC',
    x: encode(field(pair.pubKey.getAsyKeySpec(item.ECC_PK_X_BN) as bigint)),
    y: encode(field(pair.pubKey.getAsyKeySpec(item.ECC_PK_Y_BN) as bigint))
  }
  const header = encode(encoder.encodeInto(JSON.stringify({ typ: 'dpop+jwt', alg: 'ES256', jwk })))
  return { pair, header, thumbprint: await digest(JSON.stringify(jwk)) }
}

/** 共享已成功加载的密钥和公钥信息，不缓存令牌或对单次请求的证明。 */
function deviceKey(): Promise<DeviceKey> {
  if (!pendingKey) {
    pendingKey = loadDeviceKey().catch(() => {
      pendingKey = undefined
      throw new Error('无法打开鸿蒙设备授权密钥，请解锁设备后重试')
    })
  }
  return pendingKey
}

/** 登录时将当前安装的公钥指纹绑定到刷新凭据。 */
export async function thumbprint(): Promise<string> {
  return (await deviceKey()).thumbprint
}

/** 对每个中继请求签发独立的 RFC 9449 证明。换取令牌时省略 ath，资源请求携带令牌摘要。 */
export async function createProof(method: string, target: string, accessToken?: string): Promise<string> {
  const parsed = url.URL.parseURL(target)
  parsed.hash = ''
  parsed.search = ''
  const key = await deviceKey()
  const claims = {
    htm: method.toUpperCase(), htu: parsed.href, jti: util.generateRandomUUID(false),
    iat: Math.floor(Date.now() / 1000), ath: accessToken ? await digest(accessToken) : undefined
  }
  const input = key.header + '.' + encode(encoder.encodeInto(JSON.stringify(claims)))
  const signer = cryptoFramework.createSign(signatureAlgorithm)
  await signer.init(key.pair.priKey)
  const signature = await signer.sign({ data: encoder.encodeInto(input) })
  // 系统负责解析 DER。JWS 传输的是两个签名分量的固定宽度拼接。
  const spec = cryptoFramework.SignatureUtils.genEccSignatureSpec(signature.data)
  const raw = new Uint8Array(64)
  raw.set(field(spec.r))
  raw.set(field(spec.s), 32)
  return input + '.' + encode(raw)
}
