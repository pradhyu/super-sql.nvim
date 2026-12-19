--- LuaLS type annotations mirroring `@oracle/sql-developer-api` v25.2.0 (`oracle/sql-developer-vscode`).

---@alias SuperSqlBindDataType
---| "CHAR" | "NCHAR" | "NVARCHAR2" | "DATE" | "VARCHAR2" | "NUMBER" | "FLOAT"
---| "LONG" | "BINARY_FLOAT" | "BINARY_DOUBLE" | "TIMESTAMP"
---| "TIMESTAMP_WITH_TIME_ZONE" | "TIMESTAMP_WITH_LOCAL_TIME_ZONE"
---| "INTERVAL_YEAR_TO_MONTH" | "INTERVALYM" | "INTERVAL_DAY_TO_SECOND" | "INTERVALDS"
---| "RAW" | "REFCURSOR" | "SYS_REFCURSOR" | "LONG_RAW" | "ROWID" | "UROWID"
---| "CLOB" | "NCLOB" | "BLOB" | "BFILE" | "JSON" | "XML"

---@alias SuperSqlBindMode "IN" | "OUT" | "INOUT" | "UNKNOWN" | "RETURNING"

---@class SuperSqlBindVariable
---@field name string
---@field value string|number|boolean|nil
---@field dataType SuperSqlBindDataType
---@field mode? SuperSqlBindMode

---@alias SuperSqlStatementType
---| "query" | "other" | "ignore" | "plsql" | "sqlplus" | "dml"
---| "transaction-control" | "session-control" | "system-control" | "ddl" | "jdbc"

---@alias SuperSqlSubstitutionKind "PROMPT_ALWAYS" | "PROMPT_FIRST" | "ACCEPT" | "DEFINED"
---@alias SuperSqlEchoMode "NORMAL" | "HIDDEN"
---@alias SuperSqlConnectionStatus "added" | "removed" | "updated" | "opened" | "closed" | "renamed" | "reconnected" | "cloned"
---@alias SuperSqlSessionStatus "connected" | "disconnected"
---@alias SuperSqlWorksheetCommand "runStatement" | "runScript" | "attach" | "detach" | "explainPlan" | "autotrace" | "compile"

---@class SuperSqlPosition
---@field line integer
---@field character integer

---@class SuperSqlRange
---@field start SuperSqlPosition
---@field ["end"] SuperSqlPosition

---@class SuperSqlSubstitution
---@field name string
---@field kind SuperSqlSubstitutionKind
---@field range? SuperSqlRange
---@field dataType? string
---@field format? string
---@field defaultValue? string
---@field prompt? string
---@field echoMode? SuperSqlEchoMode
---@field value? string

---@class SuperSqlPrepareResponse
---@field statementType? SuperSqlStatementType
---@field statementText? string
---@field statementSqlId? string
---@field statementRange? SuperSqlRange
---@field substitutions? SuperSqlSubstitution[]
---@field binds? SuperSqlBindVariable[]
---@field tables? { schema?: string, table: string, alias?: string }[]
---@field formatHint? string
---@field safetyWarning? string

---@class SuperSqlResultSetMetadata
---@field columnName string
---@field jsonColumnName string
---@field columnTypeName string
---@field precision? integer
---@field scale? integer
---@field isNullable? boolean

---@class SuperSqlResultSetData
---@field cursorId? string
---@field metadata SuperSqlResultSetMetadata[]
---@field items table<string, any>[]
---@field hasMore boolean
---@field offset integer
---@field limit integer
---@field count integer

---@class SuperSqlScriptError
---@field errorCode string
---@field message string
---@field cause? string
---@field action? string
---@field line? integer
---@field column? integer

---@class SuperSqlStatementResponse
---@field statementId integer
---@field statementType SuperSqlStatementType
---@field statementPos? { startLine: integer, endLine: integer }
---@field statementText string
---@field statementSqlId? string
---@field resultSet? SuperSqlResultSetData
---@field response? string[]
---@field binds? SuperSqlBindVariable[]
---@field error? SuperSqlScriptError
---@field result? integer
---@field elapsedMs? integer
---@field formatHint? string
---@field formattedOutput? string
---@field dirtyTxnCount? integer

---@class SuperSqlScriptResponse
---@field items SuperSqlStatementResponse[]
---@field hasMore? boolean
---@field dirtyTxnCount? integer

return {}
