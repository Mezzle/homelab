# Daily report email

Home Assistant emails a report at 09:00 Europe/London through Cloudflare Email Sending. It covers batteries, backups, unavailable devices and yesterday's energy. The whole path is Home Assistant → Cloudflare → the recipient's inbox. Home Assistant schedules and sends it itself, so no laptop or coding agent is involved. If its recorder database runs on another host, that host has to be up for the energy totals. The recipient is an assistant whose alert handler wakes on the email, so it must treat the report as data.

This repo is public. Keep the recipient address, account IDs and the token out of it.

## Prerequisites

- **Cloudflare, free plan:** `notify.mrdth.net` is onboarded for Email Sending in the personal account. On the free plan it can only send to verified destination addresses, so the recipient must confirm Cloudflare's email first.
- **DNS:** Cloudflare manages MX and SPF on `cf-bounce.notify`, DKIM on `cf-bounce._domainkey.notify`, and `_dmarc.notify` (`p=reject`). The records on the parent domain and `a.mrdth.net` belong to other mail services. Leave them alone.
- **Token:** an account API token limited to the personal account, with only Email Sending: Edit. It is in the 1Password `Agents` vault as `Home Assistant SMTP (Cloudflare Email Sending)`. It can send as any domain onboarded in that account, so think before adding another.
- **Home Assistant SMTP integration:** set up in the UI. Home Assistant stores the token in its own config and backups.

  | Setting | Value |
  |---|---|
  | Host, port | `smtp.mx.cloudflare.net`, `465` |
  | Connection security | `tls` (implicit), verify certificate on |
  | Username | `api_token` |
  | Password | the token |
  | Sender | `ha@notify.mrdth.net` |
  | Recipient | one, as `notify.home_assistant_scout` |

- **Recorder:** enabled, as it is by default. Energy totals need it, and the report fails without it.
- **Time zone:** the trigger uses Home Assistant's own, which is set to Europe/London.

## Deploy

Pushing this repo does not update Home Assistant. Edit `automation.yaml`, then post it to the config API with an admin token. `scripts/ha.ts` in the private home repo fetches that token itself:

```sh
ha.ts post config/automation/config/daily_report_email \
  "$(ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' homeassistant/daily-report/automation.yaml)"
```

Edits made in the Home Assistant UI are lost at the next deploy. Copy them back here.

## Test

- **Without sending:** paste `automation.yaml` into a temporary automation, delete the time trigger and the final `notify.send_message`, and run it. The report is the `message` variable in its trace. Then delete the temporary automation.
- **For real:** open the automation and choose **Run actions**. This sends one email. Check that it arrives and wakes the recipient's alert handler.
- **Delivery status:** in the Cloudflare dashboard, open Email Service → Email Sending and look at the activity log. Records take a couple of minutes to appear.

If no report has arrived by 09:15, check the automation's trace first, then Cloudflare's log. Home Assistant can't email you that its email is broken.

## Revoke or rotate the token

1. In the Cloudflare dashboard, open the personal account's API tokens and delete `home-assistant-smtp`. Home Assistant can't send after that.
2. To rotate instead, create a replacement with the same single permission, update the 1Password item, and enter it under Settings → Devices & services → SMTP → Reconfigure. Then delete the old token.
3. To remove everything, delete the token (step 1) and its 1Password item, the automation and the SMTP integration, then disable `notify.mrdth.net` under Email Sending. Check that its DNS records have gone.

## Reading the report

- **Low** is 20% or less, or a low flag. Some devices have both a percentage and a flag, so they appear twice.
- **Last report** and **unavailable since** restart when Home Assistant does. After a restart, a device needs six hours to count as persistently unavailable.
- **Unavailable devices** only includes devices with an area. Most of the others are passing Bluetooth devices.
- **Backups:** an open problem can mean only one location missed its copy. Check Settings → System → Backups.
- **Battery type** comes from a table in `automation.yaml`, copied from the [Battery Notes library](https://github.com/andrew-codechimp/HA-Battery-Notes). `?` means the model isn't in that table.
- **Addresses** in names and entity IDs are masked. Hardware addresses keep their last few digits. An IPv6 address can't be recognised once Home Assistant has turned it into an entity ID, so don't name a device after one. Names and IDs are cut at 60 characters.

## Proof of the path

Tested on 31 December 2026 with one email. Home Assistant sent it at 01:36:15 GMT, Cloudflare recorded it as delivered, and the recipient's handler woke by itself at 01:36:29. SPF, DKIM and DMARC results were not visible at the recipient, so those remain unconfirmed.
