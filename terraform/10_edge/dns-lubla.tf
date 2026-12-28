resource "cloudflare_dns_record" "lubla_wildcard" {
  zone_id = var.lubla_zone_id
  name    = "*.lubla.nl"
  type    = "CNAME"
  content = cloudflare_dns_record.edge.name
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_apex" {
  zone_id = var.lubla_zone_id
  name    = "lubla.nl"
  type    = "A"
  content = hcloud_server.edge.ipv4_address
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_smtp2go_return" {
  zone_id = var.lubla_zone_id
  name    = "em1336153.lubla.nl"
  type    = "CNAME"
  content = "return.smtp2go.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_smtp2go_dkim" {
  zone_id = var.lubla_zone_id
  name    = "s1336153._domainkey.lubla.nl"
  type    = "CNAME"
  content = "dkim.smtp2go.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_smtp2go_tracking" {
  zone_id = var.lubla_zone_id
  name    = "link.lubla.nl"
  type    = "CNAME"
  content = "track.smtp2go.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_spf" {
  zone_id = var.lubla_zone_id
  name    = "lubla.nl"
  type    = "TXT"
  content = "\"v=spf1 include:spf.smtp2go.com -all\""
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_dmarc" {
  zone_id = var.lubla_zone_id
  name    = "_dmarc.lubla.nl"
  type    = "TXT"
  content = "\"v=DMARC1; p=none; rua=mailto:dmarc@lubla.nl; fo=1\""
  ttl     = 1
  proxied = false
}

import {
  to = cloudflare_dns_record.lubla_mx
  id = "${var.lubla_zone_id}/16622bbac8861ba6911dbed5fd13eb60"
}

resource "cloudflare_dns_record" "lubla_mx" {
  zone_id  = var.lubla_zone_id
  name     = "lubla.nl"
  type     = "MX"
  content  = cloudflare_dns_record.mail.name
  priority = 10
  ttl      = 1
  proxied  = false
}

resource "cloudflare_dns_record" "lubla_dkim_ed25519" {
  zone_id = var.lubla_zone_id
  name    = "v1-ed25519-20261211._domainkey.lubla.nl"
  type    = "TXT"
  content = "\"v=DKIM1; k=ed25519; h=sha256; p=wVN7y4NfhXpGNG4zHHbc+YcbeH44w+9xt8kcrZkP6gk=\""
  ttl     = 1
  proxied = false
}

resource "cloudflare_dns_record" "lubla_dkim_rsa" {
  zone_id = var.lubla_zone_id
  name    = "v1-rsa-20261211._domainkey.lubla.nl"
  type    = "TXT"
  content = "\"v=DKIM1; k=rsa; h=sha256; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAu1k6tdMmjmJODVo5PmHSDKkWdrEzgFhKMEeGJATcCi7HPPE8Zn3v54OEKD5QTE6gjOOjNAwqt0PJ+suXO+ny1+5RzT5yFWkRdFGEmhXhfePpKk/V0NKvBNnvmz4O3KXYAO7ehDbIVSSmNLBV3V7Lld0hcc3VAQnOjbdTMhA3KJzE8+ecKJ\" \"Fw/l1o/ow6AWUvjsoE11FOUOJb75c3ktACi8x6VpL2ZEn79PPjHEOWeVaRNF4zGTgsZUG+5lLg+lv4jrEG+3QaGFW0E9lo2ifPp/loHEjqSXJwm6ecDw+nX2BFUaadRVTNhXzfIvrmcLINrP8Y2iEq7dXGMx+ZxybgaQIDAQAB\""
  ttl     = 1
  proxied = false
}
