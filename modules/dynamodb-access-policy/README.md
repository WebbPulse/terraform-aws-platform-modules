# terraform-aws-dynamodb-access-policy

Renders the DynamoDB access policy a Lambda execution role needs, from three lists of table ARNs. It
creates no resources and needs no provider. `lambda-function` and `lambda-api` both build their
`dynamodb_access` grant with it, so a change to the action lists lands in both at once. Call it
directly when another role needs the same grant.

## Usage

```hcl
module "issues_access" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/dynamodb-access-policy"
  version = "2.67.0"

  access = {
    read_write = [module.tables.table_arns["issues"]]
    read_only  = [module.tables.table_arns["users"]]
    streams    = [module.tables.table_arns["issues"]]
  }
}

resource "aws_iam_role_policy" "issues_access" {
  count = module.issues_access.enabled ? 1 : 0

  role   = aws_iam_role.reporter.id
  name   = "dynamodb-access"
  policy = module.issues_access.json
}
```

## What each tier grants

| Tier | Actions | Resources |
|---|---|---|
| `read_write` | `BatchGetItem`, `BatchWriteItem`, `ConditionCheckItem`, `DeleteItem`, `DescribeTable`, `GetItem`, `PutItem`, `Query`, `Scan`, `TransactGetItems`, `TransactWriteItems`, `UpdateItem` | the table and `<table>/index/*` |
| `read_only` | `BatchGetItem`, `DescribeTable`, `GetItem`, `Query`, `Scan` | the table and `<table>/index/*` |
| `streams` | `DescribeStream`, `GetRecords`, `GetShardIterator`, plus `ListStreams` on `*` | `<table>/stream/*` |

A table listed in both `read_write` and `read_only` is granted `read_write` only, and duplicate ARNs
collapse, so lists concatenated from several domains need no cleanup. Statement ids are
`ReadWriteOwnTables`, `ReadSharedTables`, `ReadTableStreams` and `ListStreams`, and a tier with no
table renders no statement.

## Inputs

| Name | Description | Default |
|---|---|---|
| `access` | Table ARNs per tier: `read_write`, `read_only`, `streams`, each optional | `{}` |

## Outputs

| Name | Description |
|---|---|
| `enabled` | Whether `access` names any table |
| `json` | The policy document, or null when `access` names no table |
