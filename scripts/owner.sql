SELECT name AS database_name, SUSER_SNAME(owner_sid) AS owner_login FROM sys.databases WHERE name IN ('icrp_data', 'icrp_dataload');
GO
