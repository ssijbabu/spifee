// SPIFFE -> Entra workload identity federation -> Azure Database for PostgreSQL.
//
// Flow (no secrets, no passwords, no long-lived certs):
//  1. Fetch a short-lived JWT-SVID (aud=api://AzureADTokenExchange) from the local SPIRE agent.
//  2. Present it to Entra as a client assertion for the user-assigned managed identity
//     (federated identity credential: issuer = SPIRE OIDC discovery URL, subject = SPIFFE ID).
//  3. Use the resulting Entra access token as the Postgres password for the Entra principal.
package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"strings"
	"time"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore/policy"
	"github.com/Azure/azure-sdk-for-go/sdk/azidentity"
	"github.com/jackc/pgx/v5"
	"github.com/spiffe/go-spiffe/v2/svid/jwtsvid"
	"github.com/spiffe/go-spiffe/v2/workloadapi"
)

const (
	exchangeAudience = "api://AzureADTokenExchange"
	pgScope          = "https://ossrdbms-aad.database.windows.net/.default"
)

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		log.Fatalf("missing env %s", k)
	}
	return v
}

func main() {
	ctx := context.Background()
	tenantID := mustEnv("AZURE_TENANT_ID")
	clientID := mustEnv("AZURE_CLIENT_ID")
	pgHost := mustEnv("PGHOST")
	pgUser := mustEnv("PGUSER")
	pgDB := mustEnv("PGDATABASE")
	socket := mustEnv("SPIFFE_ENDPOINT_SOCKET")

	wl, err := workloadapi.New(ctx, workloadapi.WithAddr(socket))
	if err != nil {
		log.Fatalf("workload api: %v", err)
	}
	defer wl.Close()

	// Called by azidentity whenever it needs a fresh assertion.
	getAssertion := func(ctx context.Context) (string, error) {
		svid, err := wl.FetchJWTSVID(ctx, jwtsvid.Params{Audience: exchangeAudience})
		if err != nil {
			return "", fmt.Errorf("fetch JWT-SVID: %w", err)
		}
		tok := svid.Marshal()
		logClaims(tok)
		return tok, nil
	}

	cred, err := azidentity.NewClientAssertionCredential(tenantID, clientID, getAssertion, nil)
	if err != nil {
		log.Fatalf("credential: %v", err)
	}

	for {
		if err := run(ctx, cred, pgHost, pgUser, pgDB); err != nil {
			log.Printf("ERROR: %v", err)
		}
		time.Sleep(30 * time.Second)
	}
}

func run(ctx context.Context, cred *azidentity.ClientAssertionCredential, host, user, db string) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()

	at, err := cred.GetToken(ctx, policy.TokenRequestOptions{Scopes: []string{pgScope}})
	if err != nil {
		return fmt.Errorf("entra token exchange: %w", err)
	}
	log.Printf("got Entra access token for Postgres (expires %s)", at.ExpiresOn.Format(time.RFC3339))

	cfg, err := pgx.ParseConfig(fmt.Sprintf("host=%s port=5432 user=%s dbname=%s sslmode=verify-full", host, user, db))
	if err != nil {
		return err
	}
	cfg.Password = at.Token // short-lived Entra token, not a stored password

	conn, err := pgx.ConnectConfig(ctx, cfg)
	if err != nil {
		return fmt.Errorf("postgres connect: %w", err)
	}
	defer conn.Close(ctx)

	if _, err := conn.Exec(ctx, `CREATE TABLE IF NOT EXISTS visits (id bigserial PRIMARY KEY, at timestamptz NOT NULL DEFAULT now(), who text NOT NULL)`); err != nil {
		return fmt.Errorf("create table: %w", err)
	}
	if _, err := conn.Exec(ctx, `INSERT INTO visits (who) VALUES (current_user)`); err != nil {
		return fmt.Errorf("insert: %w", err)
	}
	var who string
	var n int64
	if err := conn.QueryRow(ctx, `SELECT current_user, count(*) FROM visits`).Scan(&who, &n); err != nil {
		return fmt.Errorf("query: %w", err)
	}
	log.Printf("SUCCESS: connected to %s/%s as %q, visits=%d", host, db, who, n)
	return nil
}

// logClaims prints non-sensitive JWT-SVID claims for visibility (never the token itself).
func logClaims(tok string) {
	parts := strings.Split(tok, ".")
	if len(parts) != 3 {
		return
	}
	b, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return
	}
	var c map[string]any
	if json.Unmarshal(b, &c) != nil {
		return
	}
	hb, _ := base64.RawURLEncoding.DecodeString(parts[0])
	log.Printf("JWT-SVID header=%s iss=%v sub=%v aud=%v exp=%v", hb, c["iss"], c["sub"], c["aud"], c["exp"])
}
