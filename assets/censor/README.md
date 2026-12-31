# Models for censoring

YOLOv8 models which find body parts. The app runs them on the device, nothing is uploaded.

| File | Finds | Origin | License |
| --- | --- | --- | --- |
| `photos.onnx` | Body parts in photos, covered and exposed | [NudeNet](https://github.com/notAI-tech/NudeNet) `320n`, from [deepghs/nudenet_onnx](https://huggingface.co/deepghs/nudenet_onnx) | AGPL-3.0 |
| `bodies.onnx` | Poses and heads in drawings | [booru_yolo](https://github.com/aperveyev/booru_yolo) `yolov8s_aa11`, from [deepghs/booru_yolo](https://huggingface.co/deepghs/booru_yolo) | AGPL-3.0 |
| `details.onnx` | Nipples and genitals in drawings | `censor_detect_v1.0_n` from [deepghs/anime_censor_detection](https://huggingface.co/deepghs/anime_censor_detection) | MIT |
| `faces.onnx` | Faces in drawings | `face_detect_v1.4_n` from [deepghs/anime_face_detection](https://huggingface.co/deepghs/anime_face_detection) | MIT |

`tool/shrink_censor_model.py` stored their weights as 8 bit integers, which makes them four times smaller. They find the same.
