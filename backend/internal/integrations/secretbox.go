package integrations

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"errors"
)

// SecretBox cifra credenciais de integração (integrations.credentials_enc) com AES-256-GCM.
// A chave vem de TS_SECRET_KEY (em produção, de um cofre/KMS); o banco só vê o texto cifrado.
type SecretBox struct{ aead cipher.AEAD }

func NewSecretBox(key string) *SecretBox {
	k := sha256.Sum256([]byte(key))
	block, err := aes.NewCipher(k[:])
	if err != nil {
		panic(err)
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		panic(err)
	}
	return &SecretBox{aead}
}

func (b *SecretBox) Seal(plain []byte) []byte {
	nonce := make([]byte, b.aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		panic(err)
	}
	return b.aead.Seal(nonce, nonce, plain, nil)
}

func (b *SecretBox) Open(sealed []byte) ([]byte, error) {
	n := b.aead.NonceSize()
	if len(sealed) < n {
		return nil, errors.New("credencial cifrada inválida")
	}
	return b.aead.Open(nil, sealed[:n], sealed[n:], nil)
}
