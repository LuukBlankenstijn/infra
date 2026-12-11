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
