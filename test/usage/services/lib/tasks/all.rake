task(:seed_all) { SeedFu.seed }
task(:data) { DataMigrate::DataMigrator.migrate }
task(after: "after_party:run")
