# DB Migration, pick another service with SERVICE=auth

SERVICE ?= wallet
DB_URL ?= postgres://payments:payments@localhost:5432/$(SERVICE)?sslmode=disable

MIGRATE := migrate -database $(DB_URL) -path ./db/$(SERVICE)/migrations

.PHONY: migrate-up migrate-down migrate-version migrate-new

migrate-up:
	@$(MIGRATE) up

migrate-down:
	@$(MIGRATE) down 1

migrate-version:
	@$(MIGRATE) version

migrate-new:
	@test -n "$(name)" || (echo "usage:make migrate-new name=add_migration_name" && exit 1)
	@$(MIGRATE) create -ext sql -dir ./db/$(SERVICE)/migrations -seq $(name)

serve:
	go run ./cmd/wallet/main.go