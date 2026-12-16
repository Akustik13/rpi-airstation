# Постійний ключ підпису APK

Без нього CI підписує кожну збірку новим debug-ключем, і Android не ставить нову версію поверх старої.

## 1. Створити ключ (один раз, на своєму ПК)

Потрібна Java (`keytool` є в JDK або в Android Studio: `C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe`).

```powershell
keytool -genkeypair -v -keystore airstation.jks -keyalg RSA -keysize 2048 -validity 10000 -alias airstation
```

Він попросить пароль (запам'ятайте) та ім'я/організацію (можна будь-що).
Файл `airstation.jks` збережіть у надійному місці. Якщо його втратити, оновлення знову доведеться ставити з видаленням додатку.

Перетворити на текст для GitHub (PowerShell, результат потрапить у буфер обміну):

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("airstation.jks")) | Set-Clipboard
```

## 2. Додати секрети в GitHub

Репозиторій → Settings → Secrets and variables → Actions → New repository secret:

| Назва | Значення |
|---|---|
| `ANDROID_KEYSTORE_B64` | вставити з буфера (крок вище) |
| `ANDROID_KEYSTORE_PASS` | пароль ключа |
| `ANDROID_KEY_ALIAS` | `airstation` |
| `ANDROID_KEY_PASS` | той самий пароль (якщо окремо не задавали) |

## 3. Далі

Наступна збірка буде підписана цим ключем (у лозі CI: «Release-ключ підключено»).
**Один раз** доведеться видалити старий додаток і поставити новий, бо змінився підпис. Далі всі оновлення стануть поверх.

Файли `key.properties` і `*.jks` у git не потрапляють (`android/.gitignore`).
