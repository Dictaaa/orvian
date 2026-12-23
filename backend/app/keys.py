"""Genera los secretos del archivo .env:  python -m app.keys"""
import secrets

from cryptography.fernet import Fernet

if __name__ == "__main__":
    print(f"ORVIAN_JWT_SECRET={secrets.token_urlsafe(48)}")
    print(f"ORVIAN_ENCRYPTION_KEY={Fernet.generate_key().decode()}")
