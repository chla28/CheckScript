/// `pickDirectory` renvoie une Uri de dossier : sans ce retrait, le chemin
/// garderait un « / » final.
extension DirectoryPath on Uri {
  String toDirectoryPath() => toFilePath().replaceFirst(RegExp(r'(?<=.)/$'), '');
}
