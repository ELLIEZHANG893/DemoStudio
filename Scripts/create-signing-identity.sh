#!/usr/bin/env bash
#
# Creates a local, self-signed code signing identity so that rebuilds keep their TCC grants.
#
# An ad-hoc signature makes macOS record the permission against the executable's cdhash, which
# changes on every compile — so Screen Recording has to be re-granted after every build even
# though the toggle in System Settings still looks enabled. Signing with a certificate instead
# produces a designated requirement bound to the certificate, which does not change:
#
#   designated => identifier "com.demostudio.recorder" and certificate leaf H"<cert hash>"
#
# The identity lives in its own keychain so the login keychain is left alone. It is only good
# for signing local development builds; it is not trusted by Gatekeeper and cannot be used to
# distribute anything.

set -euo pipefail

readonly IDENTITY_NAME="DemoStudio Local Signing"
readonly KEYCHAIN_NAME="demostudio-signing"
readonly KEYCHAIN_PATH="${HOME}/Library/Keychains/${KEYCHAIN_NAME}.keychain-db"
readonly PASSWORD_FILE="${HOME}/.config/demostudio/signing-keychain-password"
readonly OPENSSL="/usr/bin/openssl"

# LibreSSL ships with macOS and writes PKCS#12 files the keychain can read. OpenSSL 3 from
# Homebrew defaults to newer PBE algorithms that `security import` rejects.
if [[ ! -x "$OPENSSL" ]]; then
	echo "找不到 $OPENSSL" >&2
	exit 1
fi

# `head -c` would close the pipe early and trip `pipefail` with SIGPIPE, so the random string
# is produced without a short-circuiting reader.
random_password() {
	"$OPENSSL" rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32
}

# `security find-identity -v` will not list this certificate, because "valid" there means the
# chain evaluates against a trusted root and a self-signed certificate never will. codesign
# accepts it regardless, so the only meaningful test is to sign something.
identity_can_sign() {
	local probe_dir probe status
	probe_dir="$(mktemp -d)"
	probe="${probe_dir}/probe"
	cp /usr/bin/true "$probe"

	status=1
	if codesign --force \
		--sign "$IDENTITY_NAME" \
		--keychain "$KEYCHAIN_PATH" \
		--identifier com.demostudio.identity-check \
		"$probe" >/dev/null 2>&1; then
		status=0
	fi

	rm -rf "$probe_dir"
	return "$status"
}

# Re-running must not issue a second certificate: that would change the designated requirement
# and throw away the very permission this script exists to preserve.
if [[ -f "$KEYCHAIN_PATH" && -s "$PASSWORD_FILE" ]]; then
	if security unlock-keychain -p "$(cat "$PASSWORD_FILE")" "$KEYCHAIN_PATH" 2>/dev/null &&
		identity_can_sign; then
		echo "==> 签名身份已存在，保持不变"
		echo "    指定要求: $(codesign -d -r- /Applications/DemoStudio.app 2>/dev/null |
			grep designated || echo '（应用尚未构建）')"
		exit 0
	fi
fi

echo "==> 生成钥匙串密码"
mkdir -p "$(dirname "$PASSWORD_FILE")"
if [[ ! -s "$PASSWORD_FILE" ]]; then
	random_password >"$PASSWORD_FILE"
	chmod 600 "$PASSWORD_FILE"
fi
keychain_password="$(cat "$PASSWORD_FILE")"

if [[ ! -f "$KEYCHAIN_PATH" ]]; then
	echo "==> 创建专用钥匙串 ${KEYCHAIN_NAME}"
	security create-keychain -p "$keychain_password" "$KEYCHAIN_PATH"
fi

security unlock-keychain -p "$keychain_password" "$KEYCHAIN_PATH"
# No -t and no -l: the keychain must not re-lock behind the build script's back.
security set-keychain-settings "$KEYCHAIN_PATH"

# codesign resolves identities through the user's keychain search list, so the new keychain has
# to join it without evicting the existing entries.
if ! security list-keychains -d user | grep -q "$KEYCHAIN_NAME"; then
	echo "==> 加入钥匙串搜索列表"
	existing_keychains=()
	while IFS= read -r keychain; do
		existing_keychains+=("$keychain")
	done < <(security list-keychains -d user | sed -e 's/^[[:space:]]*//' -e 's/"//g')
	security list-keychains -d user -s "${existing_keychains[@]}" "$KEYCHAIN_PATH"
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

echo "==> 签发自签名代码签名证书"
cat >"${work_dir}/openssl.cnf" <<EOF
[req]
distinguished_name = subject
x509_extensions = extensions
prompt = no

[subject]
CN = ${IDENTITY_NAME}
O = DemoStudio

[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL" req -x509 \
	-newkey rsa:2048 \
	-sha256 \
	-days 7300 \
	-nodes \
	-keyout "${work_dir}/key.pem" \
	-out "${work_dir}/cert.pem" \
	-config "${work_dir}/openssl.cnf" 2>/dev/null

p12_password="$(random_password)"
"$OPENSSL" pkcs12 -export \
	-inkey "${work_dir}/key.pem" \
	-in "${work_dir}/cert.pem" \
	-name "$IDENTITY_NAME" \
	-out "${work_dir}/identity.p12" \
	-passout pass:"$p12_password"

echo "==> 导入钥匙串"
security import "${work_dir}/identity.p12" \
	-k "$KEYCHAIN_PATH" \
	-P "$p12_password" \
	-f pkcs12 \
	-A \
	-T /usr/bin/codesign

# Without this, codesign triggers a GUI "allow access to key" prompt on every build.
security set-key-partition-list \
	-S apple-tool:,apple:,codesign: \
	-s \
	-k "$keychain_password" \
	"$KEYCHAIN_PATH" >/dev/null

if ! identity_can_sign; then
	echo "签名身份创建失败：无法用它签名" >&2
	exit 1
fi

echo "==> 完成"
echo
echo "接下来运行 Scripts/build-app.sh，它会自动使用这个身份签名。"
echo "第一次安装后需要再授权一次屏幕录制权限，之后重新编译都不用再授权。"
