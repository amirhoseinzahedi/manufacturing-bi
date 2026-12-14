IF DB_ID(N'ManufacturingBI') IS NULL
	CREATE DATABASE ManufacturingBI
GO

USE ManufacturingBI
GO

IF SCHEMA_ID(N'stg') IS NULL EXEC (N'CREATE SCHEMA stg');
IF SCHEMA_ID(N'dwh') IS NULL EXEC (N'CREATE SCHEMA dwh');
IF SCHEMA_ID(N'etl') IS NULL EXEC (N'CREATE SCHEMA etl');
GO

SELECT name
FROM Sys.schemas
WHERE name IN (N'stg',N'dwh',N'etl')