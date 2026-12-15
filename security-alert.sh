#!/bin/bash
# security-alert.sh
#   すぐ対応が必要そうなセキュリティ更新が来ていたらメールで知らせる。
#
#   通知する条件
#     - Critical       : パッケージを問わずすべて
#     - Important      : WATCH_REGEX に一致するパッケージを含むもの
#   同じアドバイザリは REMIND_DAYS 日ごとにしか再通知しない（新規があれば即通知）。
#
#   使い方
#     security-alert.sh            チェックして、必要ならメール送信
#     security-alert.sh --dry-run  メールを送らず、本文を標準出力に出す（通知済み記録も更新しない）
#
#   設定は /etc/security-alert.conf で上書きできる（MAIL_TO など）。
#   設定ファイルの場所は環境変数 SECURITY_ALERT_CONF で変えられる。
#
#   License: MIT（LICENSE を参照）

set -uo pipefail

# ---- 設定（/etc/security-alert.conf で上書き可） -------------------------
MAIL_TO="root"
MAIL_FROM="root@$(hostname -f 2>/dev/null || hostname)"
STATE_DIR="/var/lib/security-alert"
REMIND_DAYS=3
SENDMAIL="/usr/sbin/sendmail"

# Important のときに通知するパッケージ（パッケージ名に対する正規表現）
#   既定値は「外部公開サービスとその依存ライブラリ」と「ローカル権限昇格の常連」。
#   自分の環境に合わせて /etc/security-alert.conf で上書きする。
WATCH_REGEX='^(httpd.*|mod_.*|nginx.*|php.*|openssl.*|gnutls.*|postfix.*|openssh.*|libnghttp2|nghttp2|libxml2.*|expat.*|pcre2.*|zlib.*|libzstd.*|xz.*|libcurl.*|curl.*|kernel.*|glibc.*|sudo.*|polkit.*|systemd.*|dbus.*|composer)$'

CONF_FILE="${SECURITY_ALERT_CONF:-/etc/security-alert.conf}"
# shellcheck source=/dev/null
[[ -r "$CONF_FILE" ]] && . "$CONF_FILE"
# -------------------------------------------------------------------------

DRY_RUN=0
case "${1:-}" in
    "")        ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
esac

HOST="$(hostname -s 2>/dev/null || hostname)"
STATE_FILE="$STATE_DIR/notified"
NOW="$(date +%s)"

send_mail() {
    local subject="$1" body="$2"
    local enc_subject
    enc_subject="=?UTF-8?B?$(printf '%s' "$subject" | base64 -w0)?="

    local msg
    msg="$(printf 'From: %s\nTo: %s\nSubject: %s\nMIME-Version: 1.0\nContent-Type: text/plain; charset=UTF-8\nContent-Transfer-Encoding: 8bit\n\n%s\n' \
        "$MAIL_FROM" "$MAIL_TO" "$enc_subject" "$body")"

    if (( DRY_RUN )); then
        printf 'Subject: %s\n\n%s\n' "$subject" "$body"
        return 0
    fi
    printf '%s\n' "$msg" | "$SENDMAIL" -t -f "$MAIL_FROM"
}

# ---- 更新情報の取得 -------------------------------------------------------
if ! raw="$(dnf -q --refresh updateinfo list --security 2>&1)"; then
    send_mail "[security] ${HOST}: 更新チェックに失敗しました" \
"dnf updateinfo の実行に失敗しました。手動で確認してください。

$raw"
    exit 1
fi

# 出力例: ALSA-2026:112930  Critical/Sec.  httpd-2.4.63-13.el10_3.9.x86_64
# → "ID|重要度|パッケージ名 パッケージ名 ..." にまとめる（Critical を先に）
targets="$(printf '%s\n' "$raw" | awk -v re="$WATCH_REGEX" '
    $2 ~ /\/Sec\.$/ {
        id = $1
        sev = $2; sub(/\/Sec\.$/, "", sev)
        name = $3; sub(/-[^-]+-[^-]+$/, "", name)   # NEVRA からパッケージ名だけ取り出す
        if (sev == "Critical" || (sev == "Important" && name ~ re)) {
            if (!(id in sevof)) { order[++n] = id; sevof[id] = sev }
            if (!((id, name) in had)) { had[id, name] = 1; pkgs[id] = pkgs[id] " " name }
        }
    }
    END { for (i = 1; i <= n; i++) print order[i] "|" sevof[order[i]] "|" substr(pkgs[order[i]], 2) }
' | sort -t'|' -s -k2,2)"

mkdir -p "$STATE_DIR"
touch "$STATE_FILE"

if [[ -z "$targets" ]]; then
    # 対象なし: 適用済みのアドバイザリの記録を消しておく
    (( DRY_RUN )) || : > "$STATE_FILE"
    (( DRY_RUN )) && echo "対応が必要な更新はありません。"
    exit 0
fi

# ---- 通知が必要か判定 -----------------------------------------------------
need_mail=0
new_count=0
crit_count=0
imp_count=0
declare -A is_new=()
while IFS='|' read -r id sev _; do
    last="$(awk -v id="$id" '$1 == id { print $2 }' "$STATE_FILE")"
    if [[ -z "$last" ]]; then
        is_new[$id]=1; new_count=$((new_count + 1)); need_mail=1
    elif (( NOW - last >= REMIND_DAYS * 86400 )); then
        need_mail=1
    fi
    [[ "$sev" == "Critical" ]] && crit_count=$((crit_count + 1))
    [[ "$sev" == "Important" ]] && imp_count=$((imp_count + 1))
done <<< "$targets"

if (( ! need_mail )); then
    (( DRY_RUN )) && echo "通知済みのアドバイザリのみ（再通知は ${REMIND_DAYS} 日ごと）。"
    exit 0
fi

# ---- 本文の組み立て -------------------------------------------------------
body="${HOST} に、すぐ対応したほうがよいセキュリティ更新があります。
"
ids=()
while IFS='|' read -r id sev pkgs; do
    ids+=("$id")
    info="$(dnf -q updateinfo info "$id" 2>/dev/null)"
    title="$(printf '%s\n' "$info" | awk '/^=+$/ { getline; sub(/^ +/, ""); print; exit }')"
    cves="$(printf '%s\n' "$info" | grep -oE 'CVE-[0-9]{4}-[0-9]+' | sort -u | paste -sd' ')"
    mark=""; [[ -n "${is_new[$id]:-}" ]] && mark=" 【新規】"

    body+="
■ ${id} [${sev}]${mark}
  ${title:-(タイトル取得不可)}
  対象: ${pkgs}
  CVE : ${cves:-(なし)}
"
done <<< "$targets"

if ! dnf -q needs-restarting --help >/dev/null 2>&1; then
    reboot_msg="不明（needs-restarting が使えません。dnf-plugins-core を入れてください）"
elif dnf -q needs-restarting -r >/dev/null 2>&1; then
    reboot_msg="不要"
else
    reboot_msg="必要（すでに適用済みで再起動待ちのものがあります）"
fi

body+="
----------------------------------------
詳細:
  dnf updateinfo info <ID>

個別に適用:
  sudo dnf upgrade --advisory=<ID>

まとめて適用:
  sudo dnf upgrade --security

適用後の確認:
  sudo dnf needs-restarting -s   # 再起動が必要なサービス
  sudo dnf needs-restarting -r   # OS の再起動が必要か
  （ライブラリの更新は、使っているサービスを再起動するまで反映されません）

現時点の OS 再起動: ${reboot_msg}
----------------------------------------
このメールは security-alert.sh が送信しています。
同じアドバイザリは ${REMIND_DAYS} 日ごとに再通知します。"

subject="[security] ${HOST}: Critical ${crit_count}件 / Important ${imp_count}件"
(( new_count > 0 )) && subject+="（新規 ${new_count}件）"

send_mail "$subject" "$body" || exit 1
(( DRY_RUN )) && exit 0

# ---- 通知済みの記録（今残っているものだけ残す） ---------------------------
tmp="$(mktemp "$STATE_DIR/notified.XXXXXX")"
for id in "${ids[@]}"; do
    printf '%s %s\n' "$id" "$NOW" >> "$tmp"
done
mv "$tmp" "$STATE_FILE"
