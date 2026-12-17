# Kemo 自己收流（com.eken.aiwit 3.2.9）

不经过 Kemo App，复刻它的信令把设备实时 H.264 画面收下来、AES 解密、落地。
基于反编译 3.2.9 整理，解密算法由 `libEZMediaUtils.so` 反汇编确认。

## 文件

| 文件 | 作用 |
|---|---|
| `kemo_pull.py` | 客户端：①HTTPS登录 ②拉配置 ③TLS命令口login ④wakeup拿pk/端口 ⑤UDP收流+AES解密 |
| `test/mock_kemo.py` | 假厂家云+假设备（HTTPS/TLS命令口/UDP推流），只本地测试用 |
| `test/test_pull.py` | 本地端到端测试，不碰真网 |

## 本地验证（已通过）

```
$ python3 test/test_pull.py
  ✓ 单元：md5/k、AES 往返、RTP 头解析
  ✓ 端到端：sign/login-k/sync-k 全通过，收 4 帧，H.264 字节级一致
全部通过 ✅
```

这证明：**两套 md5 盐算对了、三处签名服务端都认、RTP 头收发匹配、AES-128-CBC 解密字节级正确、整条五步链路逻辑自洽。** 剩下的只是真网/真设备的未知数（见下）。

## 对真设备用

```
pip install cryptography
python3 kemo_pull.py --base https://api.v2.gdxp.com \
    --user 你的账号 --pass 密码 --peer 设备udid \
    --out live.h264 --seconds 20
```
拿到 `live.h264` 后 `ffplay live.h264` 或喂给桥接程序转小橘云盘。
`--peer` 的设备 udid 跑一次就会在 list_v8 日志里打出来。

## 解密核心（反汇编确认）

```python
key = pk.encode()[:16]      # wakeup 回执里的 pk，前16字节
iv  = key                   # IV == key
明文 = AES-128-CBC(key, iv).decrypt(密文整块)
```

## 还没走通的（需真机/真网，这里做不了）

1. **中转 vs 强制 P2P** ★：第⑤步假设设备经中转服务器出流（直接 UDP 收）。若这台固件强制 P2P，打洞在闭源 `libVCTP2P.so`，这条脚本收不到包。
   **验证**：对真设备跑一遍，看第⑤步有没有包进来。有=成立；没有=八成走 P2P。
2. **login 的 `username` 填 session_id 还是账号名**：代码默认用 list_v8 返回的 username，真机若 login err_no<0 就换成 session_id 试。
3. **`from`/`flag`/`kcp_enable` 的真实取值**：视频 from=1 确定，音频/对讲待测。

## 注意
别人家闭源 App 的逆向，仅用于理解协议/互操作。盐、域名等都是包里的事实，别外传。
