import os

DATABASES = {
    'default': {
        'ENGINE': 'django.db.backends.postgresql',
        'NAME': 'PI4_LAB',  # Nome exato da base de dados que criaste no pgAdmin
        'USER': 'postgres',                # O teu utilizador do PostgreSQL
        'PASSWORD': os.environ.get("PI4_DB_PASSWORD", ""),      # A tua password do PostgreSQL
        'HOST': 'localhost',
        'PORT': '5432',
    }
}