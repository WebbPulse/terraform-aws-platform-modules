variable "access" {
  description = <<-EOT
    DynamoDB tables a role reads and writes, by table ARN.

      read_write  tables the role owns: BatchGetItem, BatchWriteItem, ConditionCheckItem, DeleteItem,
                  DescribeTable, GetItem, PutItem, Query, Scan, TransactGetItems, TransactWriteItems
                  and UpdateItem on the table and its indexes
      read_only   shared tables the role only reads: BatchGetItem, DescribeTable, GetItem, Query and
                  Scan on the table and its indexes
      streams     tables whose stream the role reads: DescribeStream, GetRecords and GetShardIterator
                  on <table>/stream/*, plus ListStreams, which takes no resource

    The module adds /index/* and /stream/* itself. A table in both read_write and read_only is
    granted read_write only, and duplicates collapse.
  EOT

  type = object({
    read_write = optional(list(string), [])
    read_only  = optional(list(string), [])
    streams    = optional(list(string), [])
  })
  default  = {}
  nullable = false
}
