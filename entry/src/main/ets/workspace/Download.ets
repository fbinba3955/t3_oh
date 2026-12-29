import { fileIo as fs } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'

/** 以工作线程流式保存主机文件。先写缓存，HTTP 失败时不将错误响应覆盖到用户文档。 */
@Concurrent
export async function downloadWorkspaceAsset(url: string, cache: string, destination: string): Promise<void> {
  const temporary = await fs.open(cache, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC)
  const request = http.createHttp()
  let incomplete = false
  try {
    // 同时等待响应状态和最后一块数据落盘，避免在流结束事件之前复制临时文件。
    const received = new Promise<void>((resolve) => {
      request.on('dataEnd', () => resolve())
    })
    request.on('dataReceive', (chunk: ArrayBuffer): void => {
      if (incomplete) return
      try {
        if (fs.writeSync(temporary.fd, chunk) !== chunk.byteLength) incomplete = true
      } catch {
        incomplete = true
      }
    })
    const status = await request.requestInStream(url, {
      method: http.RequestMethod.GET, connectTimeout: 15000, readTimeout: 120000, usingCache: false, maxRedirects: 0
    })
    if (status !== 200) throw new Error('主机文件下载失败')
    await received
    if (incomplete) throw new Error('主机文件下载不完整')
    const file = await fs.open(destination, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    try {
      await fs.copyFile(cache, file.fd)
    } finally {
      await fs.close(file.fd)
    }
  } finally {
    request.destroy()
    await fs.close(temporary.fd)
    await fs.unlink(cache)
  }
}
