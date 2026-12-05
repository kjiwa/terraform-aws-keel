# Prints type.name of each key, vault or zone block lacking prevent_destroy = true.
/^resource "aws_(kms_key|backup_vault|route53_zone)" / {
  name = $2 "." $3
  gsub(/"/, "", name)
  open = 1
  guarded = 0
  next
}
open && /^[[:space:]]*prevent_destroy[[:space:]]*=[[:space:]]*true/ { guarded = 1 }
open && /^}/ {
  if (!guarded) print name
  open = 0
}
