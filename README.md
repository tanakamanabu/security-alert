# security-alert

RHEL 系 Linux（AlmaLinux / Rocky Linux / RHEL など）で、**すぐ対応したほうがよいセキュリティ更新だけ**をメールで知らせるシェルスクリプトです。

`dnf updateinfo list --security` は毎日のように何かしら出てくるため、全部を通知すると読まなくなりがちです。このスクリプトは重要度と対象パッケージで絞り込み、同じ通知を何度も送らないようにしています。

## 通知する条件

| 重要度 | 通知 |
| --- | --- |
| Critical | パッケージを問わずすべて |
| Important | `WATCH_REGEX` に一致するパッケージを含むものだけ |
| Moderate / Low | 通知しない |

- 新しいアドバイザリが出たら、次の実行で通知します。
- 未適用のまま残っているものは `REMIND_DAYS` 日（既定 3 日）ごとに再通知します。
- 適用して一覧から消えたものは、通知済みの記録からも消えます。
- `dnf` の実行に失敗したときは、失敗した旨のメールを送ります。

`WATCH_REGEX` の既定値は、外部に公開されがちなサービス（httpd、nginx、PHP、OpenSSL、OpenSSH、Postfix）とその依存ライブラリ、ローカル権限昇格でよく狙われるもの（kernel、glibc、sudo、polkit、systemd など）です。自分の環境に合わせて設定ファイルで上書きしてください。

## メールの例

```
Subject: [security] web01: Critical 1件 / Important 2件（新規 1件）

web01 に、すぐ対応したほうがよいセキュリティ更新があります。

■ ALSA-2026:XXXXX [Critical] 【新規】
  Critical: httpd and mod_http2 security update
  対象: httpd mod_http2
  CVE : CVE-2026-XXXXX CVE-2026-XXXXX

■ ALSA-2026:YYYYY [Important]
  Important: openssl security update
  対象: openssl-libs
  CVE : CVE-2026-YYYYY
...
現時点の OS 再起動: 必要（すでに適用済みで再起動待ちのものがあります）
```

## 必要なもの

- `dnf`（dnf 4 を想定。AlmaLinux / Rocky Linux / RHEL 8〜10 など）
- sendmail 互換の MTA（Postfix など）。外部にメールが届く設定になっていること
- `dnf needs-restarting`（`dnf-plugins-core`）。なくても動きますが、再起動要否は「不明」と表示されます
- bash 4 以降、awk、base64

## インストール

```bash
sudo install -m 755 security-alert.sh /usr/local/sbin/
sudo install -m 644 security-alert.service security-alert.timer /etc/systemd/system/
sudo cp security-alert.conf.example /etc/security-alert.conf
sudo vi /etc/security-alert.conf          # MAIL_TO を設定

# メールを送らずに本文だけ確認
sudo /usr/local/sbin/security-alert.sh --dry-run

sudo systemctl daemon-reload
sudo systemctl enable --now security-alert.timer
```

既定では毎日 8:00 前後に実行します（`security-alert.timer` の `OnCalendar` で変更できます）。

初回は対象のアドバイザリがすべて「新規」扱いになるので、該当があればその場でメールが送られます。届くかどうかの確認を兼ねて、一度手動で実行しておくのがおすすめです。

```bash
sudo systemctl start security-alert.service
journalctl -u security-alert.service
```

## 設定

`/etc/security-alert.conf` に書いた項目だけ、スクリプト内の既定値を上書きします。見本は [security-alert.conf.example](security-alert.conf.example) にあります。

| 項目 | 既定値 | 内容 |
| --- | --- | --- |
| `MAIL_TO` | `root` | 通知先（複数ならカンマ区切り） |
| `MAIL_FROM` | `root@<FQDN>` | 差出人 |
| `REMIND_DAYS` | `3` | 未適用のアドバイザリを再通知する間隔（日） |
| `WATCH_REGEX` | （スクリプト参照） | Important のときに通知するパッケージ名の正規表現 |
| `STATE_DIR` | `/var/lib/security-alert` | 通知済みの記録を置く場所 |
| `SENDMAIL` | `/usr/sbin/sendmail` | sendmail 互換コマンド |

設定ファイルの場所は環境変数 `SECURITY_ALERT_CONF` で変えられます。

## 注意点

- **セキュリティ情報（updateinfo）を配布していないリポジトリは検知できません。** 例えば Remi リポジトリの PHP など、サードパーティのリポジトリから入れたパッケージは対象外になることがあります。
- **dnf の外で入れたものは対象外です。** composer や npm などの依存パッケージは `composer audit` などで別途確認してください。
- 重要度はディストリビューション（RHEL など）が付けたものをそのまま使います。CVSS スコアでは判定していません。
- dnf 5 では動作を確認していません。

## dnf-automatic との違い

OS 標準の [dnf-automatic](https://dnf.readthedocs.io/en/latest/automatic.html) でもセキュリティ更新をメールで通知できます。こちらは次のような場合に向いています。

- 重要度や対象パッケージで絞り込んで、本当に急ぐものだけを知りたい
- 未適用の更新があっても、同じメールを毎日受け取りたくない
- 通知にアドバイザリのタイトルや CVE も載せたい

逆に、更新を自動で適用したい場合は dnf-automatic を使ってください。

## アンインストール

```bash
sudo systemctl disable --now security-alert.timer
sudo rm /etc/systemd/system/security-alert.{service,timer} /usr/local/sbin/security-alert.sh
sudo rm -r /etc/security-alert.conf /var/lib/security-alert
sudo systemctl daemon-reload
```

## License

[MIT](LICENSE)
