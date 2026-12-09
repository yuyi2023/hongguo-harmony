import { cryptoFramework } from '@kit.CryptoArchitectureKit';

/** PIN 派生：PBKDF2-SHA256，120000 次迭代；只存盐和哈希。 */
export class PinCrypto {
  static randomSalt(): string {
    try {
      const random: cryptoFramework.Random = cryptoFramework.createRandom();
      const blob: cryptoFramework.DataBlob = random.generateRandomSync(16);
      return PinCrypto.hex(blob.data);
    } catch (error) {
      return 'fallback-' + Date.now().toString(16);
    }
  }

  static async hash(pin: string, saltHex: string): Promise<string> {
    try {
      const kdf: cryptoFramework.Kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
      const spec: cryptoFramework.PBKDF2Spec = {
        algName: 'PBKDF2',
        password: pin,
        salt: PinCrypto.bytes(saltHex),
        iterations: 120000,
        keySize: 32
      };
      const secret: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
      return PinCrypto.hex(secret.data);
    } catch (error) {
      return '';
    }
  }

  static async verify(pin: string, saltHex: string, expected: string): Promise<boolean> {
    if (expected.length === 0) {
      return true;
    }
    const actual: string = await PinCrypto.hash(pin, saltHex);
    return actual.length > 0 && actual === expected;
  }

  private static hex(data: Uint8Array): string {
    let text: string = '';
    for (let index = 0; index < data.length; index++) {
      text += data[index].toString(16).padStart(2, '0');
    }
    return text;
  }

  private static bytes(hex: string): Uint8Array {
    const clean: string = hex.length % 2 === 0 ? hex : '0' + hex;
    const result: Uint8Array = new Uint8Array(clean.length / 2);
    for (let index = 0; index < result.length; index++) {
      result[index] = parseInt(clean.substring(index * 2, index * 2 + 2), 16);
    }
    return result;
  }
}
