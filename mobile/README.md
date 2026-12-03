# TaskStream — app Flutter (Item 6, versão final)

App do TaskStream ligado à API Go do Item 6 (`../backend`). Veja o README da pasta acima para subir banco e API.

```
flutter pub get
flutter run -d edge                                   # API padrão: http://localhost:8086
flutter run -d edge --dart-define=API_URL=http://<host>:8086
flutter test                                          # testes de unidade e de tela
flutter test --update-goldens test/screens_test.dart  # regenera as capturas em docs/telas
```
