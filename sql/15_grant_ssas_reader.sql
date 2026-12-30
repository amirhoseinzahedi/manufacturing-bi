/*
  15_grant_ssas_reader.sql
  Lets the Analysis Services (SSAS Tabular) instance read the warehouse when it processes the model.

  The service account of a named instance is  NT SERVICE\MSOLAP$<instance name>.
  Set @ssas_instance below to the name you chose when you installed Analysis Services
  (here: SQLSERVER2022).

  Least privilege: SELECT on the dwh schema only. The staging and etl schemas stay hidden
  from the model, and the account cannot write anything.

  Safe to run more than once.
*/
USE master;
GO
DECLARE @ssas_instance SYSNAME = N'TABULAR';
DECLARE @account SYSNAME = N'NT SERVICE\MSOLAP$' + @ssas_instance;
DECLARE @sql NVARCHAR(MAX);

IF SUSER_ID(@account) IS NULL
BEGIN
    SET @sql = N'CREATE LOGIN ' + QUOTENAME(@account) + N' FROM WINDOWS;';
    EXEC (@sql);
END;

-- the user and the grant live in the warehouse database, so they run in a batch that starts with USE
SET @sql = N'USE ManufacturingBI;
IF USER_ID(' + QUOTENAME(@account, '''') + N') IS NULL CREATE USER ' + QUOTENAME(@account) + N' FOR LOGIN ' + QUOTENAME(@account) + N';
GRANT SELECT ON SCHEMA::dwh TO ' + QUOTENAME(@account) + N';';
EXEC (@sql);

-- check: the database user and its permission (expected: one row, SELECT, GRANT, dwh)
SELECT dp.name AS database_user, pe.permission_name, pe.state_desc, sc.name AS on_schema
FROM sys.server_principals AS sp
JOIN ManufacturingBI.sys.database_principals AS dp ON dp.sid = sp.sid
LEFT JOIN ManufacturingBI.sys.database_permissions AS pe
       ON pe.grantee_principal_id = dp.principal_id AND pe.class_desc = 'SCHEMA'
LEFT JOIN ManufacturingBI.sys.schemas AS sc ON sc.schema_id = pe.major_id
WHERE sp.name = @account;
GO
