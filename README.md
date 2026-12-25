# Olist-DW-Project

# Olist SQL Server Data Warehouse — Track J (Customer Reviews)

SQL Server Data Warehouse implementation for the Olist dataset (`2017-01-01` to `2018-08-31`) on database `OlistDW_Project`, including Star Schema (`dw`), Snowflake alternative (`sf`), reporting views (`mart`), batch ETL (`etl`, `stg`), OLAP queries, and the Track J customer reviews extension.

## Repository Structure

```text
├── README.md
├── sql/
│   ├── 01_schema_and_models.sql
│   ├── 02_batch_prep_lab.sql
│   ├── 03_etl_load_procedures.sql
│   ├── 04_track_j_extension.sql
│   ├── 05_olap_queries.sql
│   └── 06_validation_and_runbook.sql
└── docs/
│      ├── Data Dictionary.md
│      └── short_report.md
└── screenshots/
        └── erd.png
