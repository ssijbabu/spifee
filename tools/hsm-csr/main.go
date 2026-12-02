// hsm-csr builds a PKCS#10 certificate signing request for a TLS certificate whose RSA private key
// lives in Azure Key Vault Managed HSM. The key never leaves the HSM: the CSR is signed by the HSM's
// "sign" operation (RS256). Authenticates with the Azure CLI login of the operator running it, who
// needs "Managed HSM Crypto User" on the key.
//
// Usage:
//
//	go run . -key https://<hsm>.managedhsm.azure.net/keys/<name>[/<version>] -cn <fqdn> -out req.csr
package main

import (
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"math/big"
	"net/url"
	"os"
	"strings"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore/to"
	"github.com/Azure/azure-sdk-for-go/sdk/azidentity"
	"github.com/Azure/azure-sdk-for-go/sdk/security/keyvault/azkeys"
)

// hsmSigner implements crypto.Signer with an RSA key held in Managed HSM.
type hsmSigner struct {
	client  *azkeys.Client
	name    string
	version string
	pub     *rsa.PublicKey
}

func (s *hsmSigner) Public() crypto.PublicKey { return s.pub }

func (s *hsmSigner) Sign(_ io.Reader, digest []byte, opts crypto.SignerOpts) ([]byte, error) {
	if opts.HashFunc() != crypto.SHA256 {
		return nil, fmt.Errorf("unsupported hash %v (only SHA-256 / RS256)", opts.HashFunc())
	}
	resp, err := s.client.Sign(context.Background(), s.name, s.version, azkeys.SignParameters{
		Algorithm: to.Ptr(azkeys.SignatureAlgorithmRS256),
		Value:     digest,
	}, nil)
	if err != nil {
		return nil, fmt.Errorf("managed HSM sign: %w", err)
	}
	return resp.Result, nil
}

func main() {
	keyURL := flag.String("key", "", "Managed HSM key ID, e.g. https://<hsm>.managedhsm.azure.net/keys/<name>")
	cn := flag.String("cn", "", "host name for the certificate (CN and DNS SAN)")
	out := flag.String("out", "req.csr", "output file (PEM)")
	flag.Parse()
	if *keyURL == "" || *cn == "" {
		flag.Usage()
		os.Exit(2)
	}

	u, err := url.Parse(*keyURL)
	if err != nil {
		log.Fatal(err)
	}
	parts := strings.Split(strings.Trim(u.Path, "/"), "/") // keys/<name>[/<version>]
	if len(parts) < 2 || parts[0] != "keys" {
		log.Fatalf("unexpected key ID %q", *keyURL)
	}
	name, version := parts[1], ""
	if len(parts) > 2 {
		version = parts[2]
	}

	cred, err := azidentity.NewAzureCLICredential(nil)
	if err != nil {
		log.Fatal(err)
	}
	client, err := azkeys.NewClient(u.Scheme+"://"+u.Host, cred, nil)
	if err != nil {
		log.Fatal(err)
	}

	key, err := client.GetKey(context.Background(), name, version, nil)
	if err != nil {
		log.Fatalf("get key: %v", err)
	}
	jwk := key.Key
	if jwk == nil || jwk.N == nil || jwk.E == nil {
		log.Fatal(errors.New("key is not an RSA key"))
	}
	pub := &rsa.PublicKey{N: new(big.Int).SetBytes(jwk.N), E: int(new(big.Int).SetBytes(jwk.E).Int64())}
	signer := &hsmSigner{client: client, name: name, version: key.Key.KID.Version(), pub: pub}

	der, err := x509.CreateCertificateRequest(rand.Reader, &x509.CertificateRequest{
		Subject:            pkix.Name{CommonName: *cn},
		DNSNames:           []string{*cn},
		SignatureAlgorithm: x509.SHA256WithRSA,
	}, signer)
	if err != nil {
		log.Fatalf("create CSR: %v", err)
	}
	csr, err := x509.ParseCertificateRequest(der)
	if err != nil {
		log.Fatal(err)
	}
	if err := csr.CheckSignature(); err != nil {
		log.Fatalf("CSR signature check failed: %v", err)
	}
	if err := os.WriteFile(*out, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE REQUEST", Bytes: der}), 0o644); err != nil {
		log.Fatal(err)
	}
	fmt.Printf("wrote %s for CN=%s, signed in Managed HSM by key %s (version %s)\n", *out, *cn, name, signer.version)
}
